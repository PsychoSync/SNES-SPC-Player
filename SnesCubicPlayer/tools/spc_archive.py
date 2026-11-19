"""Headless, resumable SPC execution evidence archive; never authorizes player controls."""

from __future__ import annotations

import argparse
import array
from concurrent.futures import ThreadPoolExecutor, as_completed
from contextlib import closing
import hashlib
import json
import math
from pathlib import Path
import sqlite3
import subprocess
import sys

import spc700
import spc_accurate as accurate
from spc_compatibility import audit
import spc_native
import spc_services
import spc_experiments

VERSION = 2
UNKNOWN_PC = 65536
KINDS = ("dsp-write", "dsp-read", "io-read", "io-write", "ram-write",
         "call", "return", "dsp-write-ignored")
SCHEMA = """
CREATE TABLE archive_meta(version INTEGER NOT NULL);
INSERT INTO archive_meta VALUES(2);
CREATE TABLE snapshots(
    sha256 TEXT PRIMARY KEY, ram_sha256 TEXT NOT NULL, initial_pc INTEGER NOT NULL,
    identification TEXT NOT NULL);
CREATE TABLE sources(
    snapshot_sha256 TEXT REFERENCES snapshots(sha256), path TEXT NOT NULL,
    PRIMARY KEY(snapshot_sha256,path));
CREATE TABLE file_errors(path TEXT PRIMARY KEY, error TEXT NOT NULL);
CREATE TABLE analyses(
    id INTEGER PRIMARY KEY, snapshot_sha256 TEXT NOT NULL REFERENCES snapshots(sha256),
    config_sha256 TEXT NOT NULL, config TEXT NOT NULL,
    identification TEXT NOT NULL,
    status TEXT NOT NULL CHECK(status IN ('running','complete','truncated','error')),
    control_authorized INTEGER NOT NULL DEFAULT 0 CHECK(control_authorized=0),
    result TEXT, error TEXT, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP);
CREATE INDEX analysis_lookup ON analyses(snapshot_sha256,config_sha256,id);
CREATE TABLE execution(
    analysis_id INTEGER REFERENCES analyses(id) ON DELETE CASCADE,
    pc INTEGER NOT NULL, hits INTEGER NOT NULL, first_bytes TEXT NOT NULL,
    last_bytes TEXT NOT NULL, PRIMARY KEY(analysis_id,pc));
CREATE TABLE observations(
    analysis_id INTEGER REFERENCES analyses(id) ON DELETE CASCADE,
    kind TEXT NOT NULL, pc INTEGER NOT NULL, address INTEGER NOT NULL,
    caller INTEGER NOT NULL, context_entry INTEGER NOT NULL, hits INTEGER NOT NULL,
    first_clock INTEGER NOT NULL, last_clock INTEGER NOT NULL, max_gap INTEGER NOT NULL,
    observed_values TEXT NOT NULL,
    PRIMARY KEY(analysis_id,kind,pc,address,caller,context_entry));
CREATE TABLE profile_expectations(
    analysis_id INTEGER REFERENCES analyses(id) ON DELETE CASCADE,
    label TEXT NOT NULL, pc INTEGER NOT NULL, kind TEXT NOT NULL,
    address INTEGER NOT NULL, observed_hits INTEGER NOT NULL,
    provenance TEXT NOT NULL);
"""
EXPERIMENT_SCHEMA = """
CREATE TABLE experiments(
    id INTEGER PRIMARY KEY,
    analysis_id INTEGER NOT NULL REFERENCES analyses(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    outcome TEXT NOT NULL CHECK(outcome IN
        ('supported','rejected','inconclusive','skipped','truncated')),
    result TEXT NOT NULL,
    control_authorized INTEGER NOT NULL DEFAULT 0 CHECK(control_authorized=0),
    UNIQUE(analysis_id,name));
"""


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def encoded(value) -> str:
    return json.dumps(value, sort_keys=True, separators=(",", ":"), allow_nan=False)


def snapshot(data: bytes) -> tuple[bytes, dict]:
    identity = audit("snapshot", data)
    identity.pop("song")
    ram = bytearray(data[0x100:0x10100])
    ram[0xFFC0:] = data[0x101C0:0x10200]
    profile = spc_services.identify(ram)
    native = spc_native.identify(ram)
    identity["exact_revision"] = (native.revision if native else
                                  profile.name if profile else None)
    identity["code_sha256"] = (spc_native.FF6_CODE_SHA256 if native else
                              profile.digest if profile else None)
    identity["control_authorized"] = False
    return bytes(ram), identity


def connect(path: Path) -> sqlite3.Connection:
    path.parent.mkdir(parents=True, exist_ok=True)
    db = sqlite3.connect(path)
    db.execute("PRAGMA foreign_keys=ON")
    tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    if "archive_meta" not in tables:
        if tables:
            db.close()
            raise ValueError(f"{path}: refusing to initialize a non-archive database")
        db.executescript(SCHEMA + EXPERIMENT_SCHEMA)
    version = db.execute("SELECT version FROM archive_meta").fetchall()
    if version == [(1,)]:
        try:
            with db:
                db.execute("BEGIN")
                db.execute(EXPERIMENT_SCHEMA)
                db.execute("UPDATE archive_meta SET version=?", (VERSION,))
        except sqlite3.Error:
            db.close()
            raise
    elif version != [(VERSION,)]:
        db.close()
        raise ValueError(f"{path}: unsupported archive schema version")
    return db


def configuration(clocks: int, warmup: int, max_sites: int, *,
                  native_probes: bool = False,
                  service_probes: bool = False,
                  probe_start: int = spc_experiments.START_CLOCKS) -> dict:
    sources = accurate.SOURCES + accurate.HEADERS + [
        Path(__file__), Path(spc_services.__file__), Path(spc_native.__file__),
        Path(sys.modules["spc_families"].__file__), Path(spc700.__file__),
        Path(accurate.__file__), Path(sys.modules[audit.__module__].__file__),
        Path(spc_experiments.__file__)]
    return {"version": VERSION, "clocks": clocks, "warmup_clocks": warmup,
            "native_probes": native_probes, "service_probes": service_probes,
            "probe_start_clocks": probe_start,
            "max_sites": max_sites, "ipl_sha256": digest(accurate.ipl_rom()),
            "implementation": {str(p.relative_to(accurate.TOOLS)): digest(p.read_bytes())
                               for p in sources}}


def analyze(data: bytes, clocks: int, warmup: int = 0, max_sites: int = 20000, *,
            native_probes: bool = False,
            service_probes: bool = False,
            probe_start: int = spc_experiments.START_CLOCKS) -> dict:
    ram, identity = snapshot(data)
    if clocks <= 0 or warmup < 0:
        raise ValueError("capture must be positive and warmup nonnegative")
    samples = power = peak = 0
    image = accurate.file_from_parts(ram, data[0x10100:0x10180], data[0x25:0x2C])
    with accurate.Emulator(image) as emu:
        for start in range(0, warmup, accurate.CLOCKS_PER_FRAME):
            emu.frame(min(accurate.CLOCKS_PER_FRAME, warmup - start))
        emu.trace_start(max_sites)
        for start in range(0, clocks, accurate.CLOCKS_PER_FRAME):
            pcm = array.array("h")
            pcm.frombytes(emu.frame_audio(min(accurate.CLOCKS_PER_FRAME, clocks - start)))
            samples += len(pcm)
            power += sum(value * value for value in pcm)
            peak = max(peak, max(map(abs, pcm), default=0))
        emu.trace_stop()
        trace = emu.trace()
        final = emu.state()
    executions = []
    for pc, hits, first, last in trace["execution"]:
        first_bytes = first.to_bytes(3, "little")[:spc700.LENGTHS[first & 255]].hex()
        last_bytes = last.to_bytes(3, "little")[:spc700.LENGTHS[last & 255]].hex()
        executions.append([pc, hits, first_bytes, last_bytes])
    sites = [[KINDS[kind], *row] for kind, *row in trace["sites"]]
    expectations = []
    profile = spc_services.identify(ram)
    if profile:
        hits = sum(row[1] for row in executions if row[0] == profile.site)
        expectations.append(["scheduler service boundary", profile.site, "execution",
                             profile.site, hits, f"exact-profile:{profile.name}"])
        if profile.name in ("super-mario-kart-timer0", "star-fox-timer0"):
            hits = sum(row[5] for row in sites
                       if row[0] == "io-read" and row[1:3] == [profile.timer, 0xFD])
            expectations.append(["timer-0 poll", profile.timer, "io-read", 0xFD,
                                 hits, f"exact-profile:{profile.name}"])
    expected_reads = []
    if identity["exact_revision"] == "akao-ff6-0200-19b6":
        expected_reads.append(("CheckInterrupts port-0 read", 0x09E1, 0xF4,
            "https://github.com/everything8215/ff6/blob/"
            "813013276c952fdd27edcf7b8b86f17291542cbf/src/spc/spc_main.asm#L1094"))
    if profile and profile.name == "super-mario-kart-timer0":
        expected_reads.append(("native port transfer", 0x08F7, 0xF4,
                               f"exact-profile:{profile.name}"))
    if profile and profile.name == "star-fox-timer0":
        expected_reads.append(("independent native SFX port-3 read", 0x2981, 0xF7,
                               f"exact-profile:{profile.name}"))
    for label, pc, address, provenance in expected_reads:
        hits = sum(row[5] for row in sites
                   if row[0] == "io-read" and row[1:3] == [pc, address])
        expectations.append([label, pc, "io-read", address, hits, provenance])
    experiments = (spc_experiments.run(image, start=probe_start, max_sites=max_sites)
                   if native_probes else [])
    if service_probes:
        experiments += spc_services.study(image, start=probe_start, max_sites=max_sites)
    return {
        "snapshot_sha256": digest(data), "identification": identity,
        "status": "truncated" if trace["dropped"] or
                  any(e["outcome"] == "truncated" for e in experiments) else "complete",
        "clocks": clocks, "warmup_clocks": warmup, "samples": samples,
        "rms_dbfs": round(10 * math.log10(power / samples / 32768**2), 3) if power else None,
        "digital_silence": peak == 0, "peak": peak,
        "trace_dropped": trace["dropped"], "context_resets": trace["context_resets"],
        "initial_pc": int.from_bytes(data[0x25:0x27], "little"),
        "final_pc": int.from_bytes(final[0x25:0x27], "little"),
        "execution": executions, "observations": sites, "expectations": expectations,
        "observed_code_sha256": digest(encoded([[r[0], r[2], r[3]]
                                               for r in executions]).encode()),
        "control_authorized": False,
        "experiments": experiments,
    }


def store(db: sqlite3.Connection, analysis_id: int, result: dict) -> None:
    with db:
        db.executemany("INSERT INTO execution VALUES(?,?,?,?,?)",
                       [(analysis_id, *row) for row in result["execution"]])
        db.executemany("INSERT INTO observations VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                       [(analysis_id, *row[:-1], encoded(row[-1]))
                        for row in result["observations"]])
        db.executemany("INSERT INTO profile_expectations VALUES(?,?,?,?,?,?,?)",
                       [(analysis_id, *row) for row in result["expectations"]])
        db.executemany(
            "INSERT INTO experiments(analysis_id,name,outcome,result) VALUES(?,?,?,?)",
            [(analysis_id, e["name"], e["outcome"], encoded(e))
             for e in result["experiments"]])
        summary = {k: v for k, v in result.items()
                   if k not in ("execution", "observations", "expectations", "experiments")}
        summary["experiments"] = [{k: v for k, v in e.items()
                                   if k not in ("traces", "host_writes")}
                                  for e in result["experiments"]]
        summary["executed_sites"] = len(result["execution"])
        summary["observation_sites"] = len(result["observations"])
        summary["expectations"] = result["expectations"]
        db.execute("UPDATE analyses SET status=?,result=? WHERE id=?",
                   (result["status"], encoded(summary), analysis_id))


def report(db: sqlite3.Connection, config_sha: str | None = None) -> dict:
    rows = db.execute("""
        SELECT a.id,a.snapshot_sha256,a.config_sha256,a.status,a.result,a.error,
               a.identification
        FROM analyses a
        WHERE a.id IN (
            SELECT MAX(id) FROM analyses GROUP BY snapshot_sha256,config_sha256)
        AND (? IS NULL OR a.config_sha256=?)
        ORDER BY a.id
    """, (config_sha, config_sha)).fetchall()
    results = [{"id": i, "snapshot_sha256": sha, "config_sha256": config,
                "status": status, "result": json.loads(result) if result else None,
                "error": error, "identification": json.loads(identity)}
               for i, sha, config, status, result, error, identity in rows]
    counts = {status: sum(r["status"] == status for r in results)
              for status in ("complete", "truncated", "error", "running")}
    outcomes = {status: sum(e["outcome"] == status for r in results
                            for e in (r["result"] or {}).get("experiments", []))
                for status in ("supported", "rejected", "inconclusive", "skipped", "truncated")}
    return {"schema_version": VERSION, "snapshots": db.execute(
                "SELECT COUNT(*) FROM snapshots").fetchone()[0],
            "sources": db.execute("SELECT COUNT(*) FROM sources").fetchone()[0],
            "latest_analyses": counts, "analyses": results,
            "experiment_outcomes": outcomes,
            "file_errors": [dict(zip(("path", "error"), row)) for row in db.execute(
                "SELECT path,error FROM file_errors ORDER BY path")],
            "control_authorized": False,
            "limits": ["complete means the bounded observation finished, not compatibility",
                       "profile expectations are separate from discovered execution",
                       "call context may start mid-function or reset after unmatched returns",
                       "observed code hashes are not validated engine fingerprints",
                       "native experiments are opt-in and allowlisted, not arbitrary fuzzing",
                       "supported experiments do not authorize ROM controls",
                       "no Ghidra analysis or hardware validation"]}


def worker(job: tuple) -> tuple[int, dict | None, str | None]:
    analysis_id, path, sha, config, timeout = job
    command = [sys.executable, str(Path(__file__).resolve()), "_worker", str(path),
               "--sha256", sha, "--clocks", str(config["clocks"]),
               "--warmup", str(config["warmup_clocks"]), "--max-sites", str(config["max_sites"]),
               "--probe-start-clocks", str(config.get("probe_start_clocks",
                                                      spc_experiments.START_CLOCKS)),
               "--config-sha256", digest(encoded(config).encode())]
    if config.get("native_probes"):
        command.append("--native-probes")
    if config.get("service_probes"):
        command.append("--service-probes")
    try:
        process = subprocess.run(command, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return analysis_id, None, f"worker timed out after {timeout} seconds"
    except OSError as exc:
        return analysis_id, None, f"worker could not start: {exc}"
    if process.returncode:
        return analysis_id, None, f"worker exit {process.returncode}: {process.stderr[-4000:]}"
    try:
        result = json.loads(process.stdout)
    except json.JSONDecodeError as exc:
        return analysis_id, None, f"invalid worker JSON: {exc}: {process.stdout[-1000:]}"
    if not isinstance(result, dict):
        return analysis_id, None, "invalid worker result: expected a JSON object"
    if result.get("snapshot_sha256") != sha:
        return analysis_id, None, "source changed during analysis"
    return analysis_id, result, None


def scan(db: sqlite3.Connection, paths: list[Path], config: dict, *,
         timeout: float = 30, jobs: int = 1, retry_errors: bool = False) -> dict:
    config_sha = digest(encoded(config).encode())
    queued, seen = [], set()
    resumed = duplicates = invalid = 0
    for path in paths:
        try:
            if path.stat().st_size > 8 * 1024 * 1024:
                raise ValueError("SPC input exceeds the 8 MiB inspection limit")
            data = path.read_bytes()
            ram, identity = snapshot(data)
        except (OSError, ValueError) as exc:
            with db:
                db.execute("INSERT OR REPLACE INTO file_errors VALUES(?,?)", (str(path), str(exc)))
            print(f"INVALID {path}: {exc}", file=sys.stderr)
            invalid += 1
            continue
        sha = digest(data)
        with db:
            db.execute("INSERT OR IGNORE INTO snapshots VALUES(?,?,?,?)",
                       (sha, digest(ram), int.from_bytes(data[0x25:0x27], "little"),
                        encoded(identity)))
            db.execute("INSERT OR IGNORE INTO sources VALUES(?,?)", (sha, str(path)))
            db.execute("DELETE FROM file_errors WHERE path=?", (str(path),))
        if sha in seen:
            duplicates += 1
            continue
        seen.add(sha)
        previous = db.execute(
            "SELECT status FROM analyses WHERE snapshot_sha256=? AND config_sha256=? "
            "ORDER BY id DESC LIMIT 1", (sha, config_sha)).fetchone()
        if previous and (previous[0] == "complete" or
                         previous[0] in ("error", "truncated") and not retry_errors):
            resumed += 1
            continue
        with db:
            cursor = db.execute(
                "INSERT INTO analyses(snapshot_sha256,config_sha256,config,identification,status) "
                "VALUES(?,?,?,?,'running')", (sha, config_sha, encoded(config), encoded(identity)))
        queued.append((cursor.lastrowid, path, sha, config, timeout))
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        pending = [pool.submit(worker, job) for job in queued]
        for future in as_completed(pending):
            analysis_id, result, error = future.result()
            if error:
                with db:
                    db.execute("UPDATE analyses SET status='error',error=? WHERE id=?",
                               (error, analysis_id))
                print(f"ERROR analysis={analysis_id}: {error}", file=sys.stderr)
            else:
                store(db, analysis_id, result)
                print(f"{result['status'].upper()} analysis={analysis_id} "
                      f"revision={result['identification']['exact_revision']} "
                      f"sites={len(result['observations'])}", file=sys.stderr)
                for experiment in result["experiments"]:
                    print(f"  {experiment['name']}: {experiment['outcome'].upper()} "
                          f"({experiment['reason']})", file=sys.stderr)
    return {"queued": len(queued), "resumed": resumed, "duplicates": duplicates,
            "invalid": invalid, "config_sha256": config_sha, "archive": report(db, config_sha)}


def input_paths(inputs: list[str]) -> list[Path]:
    found = set()
    for value in inputs:
        path = Path(value).resolve(strict=True)
        if path.is_dir():
            found.update(p for p in path.rglob("*") if p.is_file() and p.suffix.lower() == ".spc")
        else:
            found.add(path)
    return sorted(found)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    run = commands.add_parser("scan")
    run.add_argument("inputs", nargs="+")
    run.add_argument("--db", type=Path, required=True)
    run.add_argument("--out", type=Path)
    run.add_argument("--seconds", type=float, default=3)
    run.add_argument("--warmup-seconds", type=float, default=0)
    run.add_argument("--timeout", type=float, default=30)
    run.add_argument("--jobs", type=int, default=1)
    run.add_argument("--max-sites", type=int, default=20000)
    run.add_argument("--retry-errors", action="store_true")
    run.add_argument("--native-probes", action="store_true",
                     help="run isolated allowlisted native transport/gain experiments")
    run.add_argument("--service-probes", action="store_true",
                     help="run isolated FF4 scheduler-service research, never ROM authorization")
    run.add_argument("--probe-start-seconds", type=float, default=3,
                     help="native-probe warmup before a 64 ms idle-port release")
    show = commands.add_parser("report")
    show.add_argument("--db", type=Path, required=True)
    show.add_argument("--out", type=Path)
    internal = commands.add_parser("_worker", help=argparse.SUPPRESS)
    internal.add_argument("path", type=Path)
    internal.add_argument("--sha256", required=True)
    internal.add_argument("--clocks", type=int, required=True)
    internal.add_argument("--warmup", type=int, required=True)
    internal.add_argument("--max-sites", type=int, required=True)
    internal.add_argument("--config-sha256", required=True)
    internal.add_argument("--native-probes", action="store_true")
    internal.add_argument("--service-probes", action="store_true")
    internal.add_argument("--probe-start-clocks", type=int, default=spc_experiments.START_CLOCKS)
    args = parser.parse_args(argv)
    try:
        if args.command == "_worker":
            data = args.path.read_bytes()
            if digest(data) != args.sha256:
                raise ValueError("source changed before analysis")
            def unchanged():
                actual = configuration(args.clocks, args.warmup, args.max_sites,
                                       native_probes=args.native_probes,
                                       service_probes=args.service_probes,
                                       probe_start=args.probe_start_clocks)
                if digest(encoded(actual).encode()) != args.config_sha256:
                    raise ValueError("analysis implementation or IPL changed during the batch")
            unchanged()
            result = analyze(data, args.clocks, args.warmup, args.max_sites,
                             native_probes=args.native_probes, service_probes=args.service_probes,
                             probe_start=args.probe_start_clocks)
            unchanged()
            print(encoded(result))
            return 0
        if args.command == "scan":
            if not (math.isfinite(args.seconds) and 0 < args.seconds <= 600 and
                    math.isfinite(args.warmup_seconds) and 0 <= args.warmup_seconds <= 600 and
                    math.isfinite(args.timeout) and args.timeout > 0 and
                    math.isfinite(args.probe_start_seconds) and 0 <= args.probe_start_seconds <= 600 and
                    1 <= args.jobs <= 8 and 1 <= args.max_sites <= 1_000_000):
                raise ValueError("seconds: (0,600], warmup: [0,600], timeout: >0, "
                                 "probe-start: [0,600], jobs: 1..8, max-sites: 1..1000000")
            clocks = round(args.seconds * 1024000)
            if not clocks:
                raise ValueError("capture duration rounds to zero SPC clocks")
            config = configuration(clocks, round(args.warmup_seconds * 1024000), args.max_sites,
                                   native_probes=args.native_probes,
                                   service_probes=args.service_probes,
                                   probe_start=round(args.probe_start_seconds * 1024000))
            accurate.library()
            paths = input_paths(args.inputs)
            if not paths:
                raise ValueError("no SPC inputs found")
            with closing(connect(args.db)) as db:
                result = scan(db, paths, config, timeout=args.timeout,
                              jobs=args.jobs, retry_errors=args.retry_errors)
        else:
            if not args.db.is_file():
                raise FileNotFoundError(args.db)
            with closing(connect(args.db)) as db:
                result = report(db)
        text = json.dumps(result, indent=2, allow_nan=False) + "\n"
        if args.out:
            args.out.parent.mkdir(parents=True, exist_ok=True)
            args.out.write_text(text)
        else:
            print(text, end="")
        archive = result.get("archive", result)
        counts = archive["latest_analyses"]
        return int(bool(archive["file_errors"] or counts["error"] or
                        counts["truncated"] or counts["running"] or
                        archive["experiment_outcomes"]["truncated"]))
    except (OSError, ValueError, RuntimeError, sqlite3.Error) as exc:
        print(f"spc_archive: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
