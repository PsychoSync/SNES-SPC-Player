import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from contextlib import closing

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import spc_accurate as accurate
import spc_archive as archive


def fixture():
    ram = bytearray(65536)
    ram[0x200:0x207] = bytes.fromhex("e4 fd 3f 10 02 2f f9")
    ram[0x210:0x219] = bytes.fromhex("e8 0c c4 f2 e8 40 c4 f3 6f")
    return accurate.file_from_parts(ram, bytes(128), bytes([0, 2, 0, 0, 0, 0, 0xEF]))


class EvidenceArchive(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.db = archive.connect(self.root / "archive.sqlite")
        self.ipl = mock.patch.object(accurate, "ipl_rom", return_value=bytes(64))
        self.ipl.start()
        self.config = {"clocks": 1024, "warmup_clocks": 0, "max_sites": 1000}

    def tearDown(self):
        self.ipl.stop()
        self.db.close()
        self.tmp.cleanup()

    def worker(self, job):
        i, path, _, config, _ = job
        return i, archive.analyze(path.read_bytes(), config["clocks"],
                                 config["warmup_clocks"], config["max_sites"],
                                 native_probes=config.get("native_probes", False),
                                 probe_start=config.get("probe_start_clocks", 0)), None

    def source(self, name="song.spc", data=None):
        path = self.root / name
        path.write_bytes(data if data is not None else fixture())
        return path

    def test_archive_preserves_discovered_accesses_without_promoting_unknowns(self):
        path = self.source("Final Fantasy 6.spc")
        with mock.patch.object(archive, "worker", side_effect=self.worker):
            result = archive.scan(self.db, [path], self.config)
        analysis = result["archive"]["analyses"][0]
        self.assertEqual(analysis["status"], "complete")
        self.assertTrue(analysis["result"]["digital_silence"])
        self.assertIsNone(analysis["identification"]["exact_revision"])
        self.assertFalse(analysis["identification"]["control_authorized"])
        self.assertEqual(self.db.execute(
            "SELECT pc,context_entry,caller FROM observations WHERE kind='dsp-write'"
        ).fetchall(), [(0x216, 0x210, 0x202)])
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM profile_expectations").fetchone()[0], 0)
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute("UPDATE analyses SET control_authorized=1")

    def test_content_dedup_resume_and_configuration_invalidation(self):
        paths = [self.source(), self.source("same content.spc")]
        with mock.patch.object(archive, "worker", side_effect=self.worker) as run:
            first = archive.scan(self.db, paths, self.config)
            self.assertEqual((first["queued"], first["duplicates"]), (1, 1))
            second = archive.scan(self.db, paths, self.config)
            self.assertEqual(second["resumed"], 1)
            self.assertEqual(run.call_count, 1)
            changed = archive.scan(self.db, paths, {**self.config, "clocks": 2048})
            self.assertEqual(changed["queued"], 1)
        self.assertEqual(archive.report(self.db)["snapshots"], 1)
        self.assertEqual(archive.report(self.db)["sources"], 2)
        self.assertEqual(len(archive.report(self.db)["analyses"]), 2)

    def test_truncation_is_retained_and_retry_does_not_erase_failed_attempts(self):
        path = self.source()
        limited = {**self.config, "max_sites": 1}
        with mock.patch.object(archive, "worker", side_effect=self.worker):
            result = archive.scan(self.db, [path], limited)
            self.assertEqual(result["archive"]["latest_analyses"]["truncated"], 1)
            self.assertEqual(archive.scan(self.db, [path], limited)["resumed"], 1)
            archive.scan(self.db, [path], limited, retry_errors=True)
            complete = archive.scan(self.db, [path], self.config)
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM analyses").fetchone()[0], 3)
        self.assertEqual(complete["archive"]["latest_analyses"]["complete"], 1)
        self.assertEqual(complete["archive"]["latest_analyses"]["truncated"], 0)

    def test_worker_failure_is_explicit_and_unfinished_attempts_resume(self):
        path = self.source()
        with mock.patch.object(archive, "worker",
                               side_effect=lambda job: (job[0], None, "test timeout")):
            result = archive.scan(self.db, [path], self.config)
        self.assertEqual(result["archive"]["latest_analyses"]["error"], 1)
        self.assertEqual(result["archive"]["analyses"][0]["error"], "test timeout")
        self.db.execute("UPDATE analyses SET status='running'")
        self.db.commit()
        with mock.patch.object(archive, "worker", side_effect=self.worker):
            recovered = archive.scan(self.db, [path], self.config)
        self.assertEqual(recovered["queued"], 1)
        self.assertEqual(recovered["archive"]["latest_analyses"]["complete"], 1)
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM analyses").fetchone()[0], 2)

    def test_invalid_sources_are_recorded_and_repair_clears_the_file_error(self):
        path = self.source(data=b"not an SPC")
        with mock.patch.object(archive, "worker", side_effect=self.worker):
            result = archive.scan(self.db, [path], self.config)
            self.assertEqual(result["invalid"], 1)
            self.assertEqual(len(result["archive"]["file_errors"]), 1)
            path.write_bytes(fixture())
            repaired = archive.scan(self.db, [path], self.config)
        self.assertEqual(repaired["archive"]["file_errors"], [])

    def test_subprocess_timeout_is_not_a_success_shaped_result(self):
        job = (7, self.source("space in filename.spc"), "hash", self.config, 0.1)
        with mock.patch.object(subprocess, "run",
                               side_effect=subprocess.TimeoutExpired("worker", 0.1)):
            i, result, error = archive.worker(job)
        self.assertEqual(i, 7)
        self.assertIsNone(result)
        self.assertIn("timed out", error)

    def test_worker_rejects_source_changes_and_nonobject_json(self):
        job = (7, self.source(), "expected-hash", self.config, 1)
        for output, message in (("[]", "expected a JSON object"),
                                ('{"snapshot_sha256":"changed"}', "source changed")):
            with self.subTest(output=output), mock.patch.object(
                    subprocess, "run",
                    return_value=subprocess.CompletedProcess([], 0, stdout=output, stderr="")):
                _, result, error = archive.worker(job)
                self.assertIsNone(result)
                self.assertIn(message, error)

    def test_internal_worker_rejects_a_changed_implementation(self):
        path = self.source()
        with mock.patch.object(archive, "configuration", return_value=self.config), \
                mock.patch.object(sys, "stderr") as errors:
            code = archive.main(["_worker", str(path), "--sha256", archive.digest(path.read_bytes()),
                                 "--config-sha256", "different", "--clocks", "1024",
                                 "--warmup", "0", "--max-sites", "1000"])
        self.assertEqual(code, 1)
        self.assertIn("implementation or IPL changed",
                      "".join(str(call.args[0]) for call in errors.write.call_args_list))

    def test_shadow_ram_is_restored_before_emulation(self):
        ram = bytearray(65536)
        ram[0xFFC0:0xFFC2] = bytes.fromhex("2f fe")
        data = bytearray(accurate.file_from_parts(
            ram, bytes(128), bytes([0xC0, 0xFF, 0, 0, 0, 0, 0xEF])))
        data[0x100 + 0xFFC0] = 0xFF
        result = archive.analyze(data, 1024)
        self.assertEqual(result["execution"], [[0xFFC0, 256, "2ffe", "2ffe"]])

    def test_refuses_to_initialize_an_unrelated_database(self):
        path = self.root / "other.sqlite"
        with closing(sqlite3.connect(path)) as db:
            db.execute("CREATE TABLE unrelated(value TEXT)")
        with self.assertRaisesRegex(ValueError, "non-archive"):
            archive.connect(path)

    def test_version_one_upgrade_preserves_existing_evidence(self):
        path = self.source()
        with mock.patch.object(archive, "worker", side_effect=self.worker):
            archive.scan(self.db, [path], self.config)
        with self.db:
            self.db.execute("DROP TABLE experiments")
            self.db.execute("UPDATE archive_meta SET version=1")
        self.db.close()
        self.db = archive.connect(self.root / "archive.sqlite")
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM analyses").fetchone()[0], 1)
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM observations").fetchone()[0], 8)
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM experiments").fetchone()[0], 0)
        self.assertEqual(self.db.execute("PRAGMA foreign_key_check").fetchall(), [])

    def test_opt_in_records_skipped_unknown_probes_without_authorizing_them(self):
        path = self.source()
        with mock.patch.object(archive, "worker", side_effect=self.worker):
            result = archive.scan(self.db, [path], {**self.config, "native_probes": True})
        self.assertEqual(result["archive"]["experiment_outcomes"]["skipped"], 1)
        self.assertEqual(self.db.execute("SELECT name,outcome FROM experiments").fetchall(),
                         [("native-controls", "skipped")])
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute("UPDATE experiments SET control_authorized=1")

    def test_failed_upgrade_rolls_back_ddl_and_preserves_version_one(self):
        with self.db:
            self.db.execute("DROP TABLE experiments")
            self.db.execute("UPDATE archive_meta SET version=1")
        real_connect = sqlite3.connect

        class FailingUpgrade(sqlite3.Connection):
            def execute(self, sql, *args):
                if sql.startswith("UPDATE archive_meta"):
                    raise sqlite3.OperationalError("simulated metadata failure")
                return super().execute(sql, *args)

        with mock.patch.object(sqlite3, "connect",
                               side_effect=lambda path: real_connect(path, factory=FailingUpgrade)):
            with self.assertRaisesRegex(sqlite3.OperationalError, "metadata failure"):
                archive.connect(self.root / "archive.sqlite")
        self.assertEqual(self.db.execute("SELECT version FROM archive_meta").fetchall(), [(1,)])
        self.assertEqual(self.db.execute(
            "SELECT name FROM sqlite_master WHERE name='experiments'").fetchall(), [])

    def check_known(self, variable, expected):
        data = Path(os.environ[variable]).read_bytes()
        result = archive.analyze(data, 1024000)
        self.assertEqual(result["identification"]["exact_revision"], expected)
        self.assertEqual(result["status"], "complete")
        self.assertTrue(result["expectations"])
        self.assertTrue(all(row[4] > 0 for row in result["expectations"]))
        ram, _ = archive.snapshot(data)
        native = archive.spc_native.identify(ram)
        address = (archive.spc_native.FF6_CODE_START if native else
                   archive.spc_services.identify(ram).start)
        changed = bytearray(data)
        changed[0x100 + address] ^= 1
        _, identity = archive.snapshot(changed)
        self.assertIsNone(identity["exact_revision"])
        self.assertFalse(identity["control_authorized"])

    @unittest.skipUnless(os.environ.get("SPC_FAMILIES_FF6"), "optional user-owned FF6 fixture")
    def test_ff6_command_reader_is_rediscovered_without_authorizing_controls(self):
        self.check_known("SPC_FAMILIES_FF6", "akao-ff6-0200-19b6")

    @unittest.skipUnless(os.environ.get("SPC_SERVICES_KART"), "optional user-owned Kart fixture")
    def test_kart_timer_and_transfer_are_rediscovered(self):
        self.check_known("SPC_SERVICES_KART", "super-mario-kart-timer0")

    @unittest.skipUnless(os.environ.get("SPC_SERVICES_FOX"), "optional user-owned Fox fixture")
    def test_fox_timer_and_independent_sfx_reader_are_rediscovered(self):
        self.check_known("SPC_SERVICES_FOX", "star-fox-timer0")


if __name__ == "__main__":
    unittest.main()
