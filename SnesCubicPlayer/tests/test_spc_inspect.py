from contextlib import closing
from pathlib import Path
import json
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import spc_archive as archive
import spc_inspect as inspect
from tests.test_spc_archive import fixture


class EvidenceInspector(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.path = self.root / "archive.sqlite"
        self.db = archive.connect(self.path)

    def tearDown(self):
        self.db.close()
        self.tmp.cleanup()

    def add(self, name, pcs, *, exact=None, changed=None):
        data = bytearray(fixture())
        data[0x2e] = ord(name)
        path = self.root / (name + ".spc")
        path.write_bytes(data)
        ram, identity = archive.snapshot(data)
        if exact:
            identity.update(exact_revision=exact, code_sha256="a" * 64)
        sha = archive.digest(data)
        with self.db:
            self.db.execute("INSERT INTO snapshots VALUES(?,?,?,?)",
                            (sha, archive.digest(ram), 0x200, archive.encoded(identity)))
            self.db.execute("INSERT INTO sources VALUES(?,?)", (sha, str(path)))
            cursor = self.db.execute(
                "INSERT INTO analyses(snapshot_sha256,config_sha256,config,identification,status,result) "
                "VALUES(?,'cfg','{}',?,'complete',?)",
                (sha, archive.encoded(identity), '{"trace_dropped":0}'))
            for pc in pcs:
                length = archive.spc700.LENGTHS[ram[pc]]
                code = ram[pc:pc + length].hex()
                self.db.execute("INSERT INTO execution VALUES(?,?,?,?,?)",
                                (cursor.lastrowid, pc, 1, code, changed or code))
        return cursor.lastrowid, path

    def test_complete_link_rejects_subset_bridge_between_different_coverage(self):
        self.add("A", [0x200, 0x202, 0x210])
        self.add("B", [0x200, 0x202])
        self.add("C", [0x200, 0x202, 0x212])
        result = inspect.cluster(self.db, "cfg", min_shared=2, overlap=0.8)
        self.assertEqual(sorted(len(g["members"]) for g in result["groups"]), [1, 2])
        self.assertTrue(all(not g["control_authorized"] for g in result["groups"]))

    def test_unknown_mutation_never_joins_exact_revision_group(self):
        self.add("A", [0x200, 0x202], exact="known")
        self.add("B", [0x200, 0x202])
        result = inspect.cluster(self.db, "cfg", min_shared=2)
        self.assertEqual(len(result["groups"]), 2)
        self.assertEqual({g["classification"] for g in result["groups"]},
                         {"exact-signature", "candidate-only"})

    def test_conflicting_observed_bytes_cannot_merge(self):
        a = {"stable": {0x200: "e4fd", 0x202: "3f1002"},
             "identification": {"detection": {"family": "unknown"}}}
        b = {**a, "stable": {0x200: "e4fe", 0x202: "3f1002"}}
        self.assertFalse(inspect.compatible(a, b, 2, 0.8))

    def test_dynamic_and_generated_code_are_excluded_from_static_seeds(self):
        analysis, _ = self.add("A", [0x200, 0x202], changed="00")
        item = inspect.evidence(self.db, analysis)
        self.assertEqual(item["stable"], {})
        self.assertEqual(len(item["excluded_execution"]), 2)
        with self.db:
            self.db.execute("UPDATE execution SET first_bytes='e4fe',last_bytes='e4fe'")
        self.assertEqual(inspect.evidence(self.db, analysis)["stable"], {})

    def test_latest_failed_attempt_does_not_fall_back_to_old_complete_trace(self):
        analysis, _ = self.add("A", [0x200])
        with self.db:
            self.db.execute(
                "INSERT INTO analyses(snapshot_sha256,config_sha256,config,identification,status) "
                "SELECT snapshot_sha256,config_sha256,config,identification,'error' "
                "FROM analyses WHERE id=?", (analysis,))
        result = inspect.cluster(self.db, "cfg", min_shared=1)
        self.assertEqual(result["snapshots"], 0)
        self.assertEqual(result["excluded_analyses"][0]["reason"], "error")

    def test_source_hash_change_is_explicit_and_archive_connection_is_read_only(self):
        analysis, path = self.add("A", [0x200])
        path.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "hash changed"):
            inspect.evidence(self.db, analysis)
        with closing(inspect.read_archive(self.path)) as db:
            with self.assertRaises(archive.sqlite3.OperationalError):
                db.execute("DELETE FROM analyses")

    def test_obsolete_truncated_instruction_windows_require_recapture(self):
        analysis, _ = self.add("A", [0x200])
        with self.db:
            self.db.execute("UPDATE execution SET first_bytes='e4',last_bytes='e4'")
        with self.assertRaisesRegex(ValueError, "recapture"):
            inspect.evidence(self.db, analysis)

    def test_static_output_identity_and_instruction_discrepancies_are_verified(self):
        analysis, _ = self.add("A", [0x200])
        manifest = inspect.seeds(self.db, inspect.evidence(self.db, analysis))
        result = {k: manifest[k] for k in
                  ("analysis_id", "snapshot_sha256", "ram_sha256", "language", "control_authorized")}
        result.update(status="complete", missing_or_mismatched_instructions=0,
                      instructions=[{"pc": 0x200, "expected_bytes": "e4fd", "bytes": "e4fd"}])
        inspect.validate_static(result, manifest)
        result["instructions"][0]["bytes"] = "00"
        with self.assertRaisesRegex(ValueError, "discrepancy"):
            inspect.validate_static(result, manifest)
        result["instructions"][0]["bytes"] = "e4fd"
        result["snapshot_sha256"] = "unrelated"
        with self.assertRaisesRegex(ValueError, "snapshot_sha256"):
            inspect.validate_static(result, manifest)


if __name__ == "__main__":
    unittest.main()
