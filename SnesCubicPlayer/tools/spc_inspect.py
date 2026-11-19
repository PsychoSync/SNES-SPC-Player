"""Conservative trace clustering and local, observation-seeded Ghidra analysis."""

from __future__ import annotations

import argparse
from contextlib import closing
import hashlib
import json
import math
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile

import spc_archive as archive

SCRIPT = Path(__file__).parent / "ghidra" / "SpcEvidence.java"
LANGUAGE = "spc700:LE:16:default"


def read_archive(path: Path) -> sqlite3.Connection:
    db = sqlite3.connect(path.resolve(strict=True).as_uri() + "?mode=ro", uri=True)
    if db.execute("SELECT version FROM archive_meta").fetchall() != [(archive.VERSION,)]:
        db.close()
        raise ValueError("unsupported evidence archive version")
    return db


def source(db, sha: str) -> tuple[bytes, list[str]]:
    warnings = []
    for (name,) in db.execute("SELECT path FROM sources WHERE snapshot_sha256=? ORDER BY path", (sha,)):
        path = Path(name)
        try:
            if path.stat().st_size > 8 * 1024 * 1024:
                raise ValueError(f"{path}: source exceeds the archive input limit")
            data = path.read_bytes()
        except OSError as exc:
            warnings.append(f"{path}: {exc}")
            continue
        if archive.digest(data) != sha:
            warnings.append(f"{path}: snapshot hash changed")
            continue
        return data, warnings
    raise ValueError(f"{sha}: no unchanged source available: {'; '.join(warnings)}")


def evidence(db, analysis_id: int) -> dict:
    row = db.execute(
        "SELECT snapshot_sha256,config_sha256,status,identification,result "
        "FROM analyses WHERE id=?", (analysis_id,)).fetchone()
    if row is None:
        raise ValueError(f"unknown analysis {analysis_id}")
    sha, config, status, identity, result = row
    if status != "complete":
        raise ValueError(f"analysis {analysis_id} is {status}, not complete")
    summary = json.loads(result)
    if summary["trace_dropped"]:
        raise ValueError(f"analysis {analysis_id} discarded observations")
    data, warnings = source(db, sha)
    ram, _ = archive.snapshot(data)
    stable, rejected = {}, []
    hits = {}
    for pc, count, first, last in db.execute(
            "SELECT pc,hits,first_bytes,last_bytes FROM execution WHERE analysis_id=? ORDER BY pc",
            (analysis_id,)):
        code = bytes.fromhex(first)
        if not code or len(code) != archive.spc700.LENGTHS[code[0]]:
            raise ValueError(f"analysis {analysis_id} PC ${pc:04X}: obsolete or invalid instruction "
                             "length; recapture with the current formatter")
        saved = bytes(ram[(pc + i) & 65535] for i in range(len(code)))
        if first != last or saved != code or 0xF0 <= pc <= 0xFF:
            rejected.append({"pc": pc, "reason": "changing, mapped, I/O or generated code"})
        else:
            stable[pc] = first
            hits[pc] = count
    return {"analysis_id": analysis_id, "snapshot_sha256": sha, "config_sha256": config,
            "identification": json.loads(identity), "stable": stable, "hits": hits,
            "excluded_execution": rejected, "source_warnings": warnings,
            "ram": ram, "registers": list(data[0x25:0x2C])}


def compatible(left: dict, right: dict, min_shared: int, overlap: float) -> bool:
    a, b = left["stable"], right["stable"]
    common = a.keys() & b.keys()
    if len(common) < min_shared or len(common) < min(len(a), len(b)) * overlap:
        return False
    if any(a[pc] != b[pc] for pc in common):
        return False
    x = left["identification"]["detection"]
    y = right["identification"]["detection"]
    if x["family"] != "unknown" and y["family"] != "unknown":
        if x["family"] != y["family"]:
            return False
        if x.get("revision") and y.get("revision") and x["revision"] != y["revision"]:
            return False
    return True


def cluster(db, config: str, min_shared: int = 128, overlap: float = 0.8) -> dict:
    if min_shared < 1 or not math.isfinite(overlap) or not 0 < overlap <= 1:
        raise ValueError("min-shared must be positive and overlap in (0,1]")
    selected = db.execute(
        "SELECT id,status FROM analyses WHERE id IN "
        "(SELECT MAX(id) FROM analyses WHERE config_sha256=? GROUP BY snapshot_sha256) "
        "ORDER BY id", (config,)).fetchall()
    if not selected:
        raise ValueError("configuration has no archived analyses; select an explicit config SHA256")
    excluded, records = [], []
    for analysis_id, status in selected:
        if status != "complete":
            excluded.append({"analysis_id": analysis_id, "reason": status})
        else:
            records.append(evidence(db, analysis_id))
    groups = []
    for item in sorted(records, key=lambda x: (-len(x["stable"]), x["snapshot_sha256"])):
        exact = item["identification"]["exact_revision"]
        fingerprint = item["identification"]["code_sha256"]
        group = next((g for g in groups if
                      (exact is not None and g["exact_revision"] == exact and
                       g["code_sha256"] == fingerprint) or
                      (exact is None and g["exact_revision"] is None and all(
                          compatible(item, member, min_shared, overlap) for member in g["items"]))),
                     None)
        if group is None:
            group = {"exact_revision": exact, "code_sha256": fingerprint, "items": []}
            groups.append(group)
        group["items"].append(item)
    output = []
    for group in groups:
        members = group.pop("items")
        member_ids = sorted(m["snapshot_sha256"] for m in members)
        output.append({
            **group, "id": archive.digest(archive.encoded(member_ids).encode()),
            "classification": "exact-signature" if group["exact_revision"] else "candidate-only",
            "representative_analysis": members[0]["analysis_id"],
            "members": [{"analysis_id": m["analysis_id"], "snapshot_sha256": m["snapshot_sha256"],
                         "family_hint": m["identification"]["detection"]["family"],
                         "revision_hint": m["identification"]["detection"].get("revision"),
                         "stable_executed_instructions": len(m["stable"]),
                         "excluded_execution_count": len(m["excluded_execution"]),
                         "source_warnings": m["source_warnings"]} for m in members],
            "control_authorized": False})
    return {"config_sha256": config, "snapshots": len(records), "groups": output,
            "excluded_analyses": excluded, "min_shared": min_shared, "minimum_overlap": overlap,
            "method": "exact signatures separately; byte-equal address overlap, complete-link candidates",
            "control_authorized": False}


def seeds(db, item: dict) -> dict:
    calls = [{"pc": pc, "target": target, "hits": hits} for pc, target, hits in db.execute(
        "SELECT pc,address,SUM(hits) FROM observations WHERE analysis_id=? AND kind='call' "
        "GROUP BY pc,address ORDER BY pc,address", (item["analysis_id"],))
        if pc in item["stable"] and target in item["stable"]]
    sites = [{"pc": pc, "kind": kind, "address": address, "context_entry": context, "hits": hits}
             for pc, kind, address, context, hits in db.execute(
                 "SELECT pc,kind,address,context_entry,SUM(hits) FROM observations WHERE analysis_id=? "
                 "AND kind IN ('io-read','io-write','dsp-read','dsp-write') "
                 "GROUP BY pc,kind,address,context_entry ORDER BY pc,kind,address,context_entry",
                 (item["analysis_id"],))
             if pc in item["stable"]]
    regs = item["registers"]
    return {"analysis_id": item["analysis_id"], "snapshot_sha256": item["snapshot_sha256"],
            "config_sha256": item["config_sha256"],
            "ram_sha256": archive.digest(item["ram"]), "language": LANGUAGE,
            "initial_pc": regs[0] + regs[1] * 256, "psw": regs[5],
            "instructions": [{"pc": pc, "hex": code, "hits": item["hits"][pc]}
                             for pc, code in sorted(item["stable"].items())],
            "calls": calls, "sites": sites,
            "excluded_execution": item["excluded_execution"],
            "control_authorized": False}


def validate_static(result: dict, manifest: dict) -> None:
    if result.get("control_authorized") is not False:
        raise ValueError("Ghidra result must explicitly leave control_authorized false")
    for key in ("analysis_id", "snapshot_sha256", "ram_sha256", "language", "control_authorized"):
        if result.get(key) != manifest[key]:
            raise ValueError(f"Ghidra result {key} disagrees with input evidence")
    actual = result.get("instructions", [])
    expected = {r["pc"]: r["hex"] for r in manifest["instructions"]}
    if len(actual) != len(expected) or {r["pc"]: r["expected_bytes"] for r in actual} != expected:
        raise ValueError("Ghidra result does not cover the requested observed instruction set")
    mismatches = sum(r.get("bytes") != expected[r["pc"]] for r in actual)
    if result.get("missing_or_mismatched_instructions") != mismatches:
        raise ValueError("Ghidra instruction discrepancy count is inconsistent")
    if result.get("status") != ("partial" if mismatches else "complete"):
        raise ValueError("Ghidra status disagrees with decoded evidence")


def ghidra(db, analysis_id: int, home: Path, output: Path, *, timeout: float = 180,
           max_functions: int = 32) -> dict:
    if not math.isfinite(timeout) or timeout <= 0 or not 1 <= max_functions <= 256:
        raise ValueError("timeout must be positive and max-functions in [1,256]")
    executable = home.resolve(strict=True) / "support/analyzeHeadless"
    if not executable.is_file():
        raise ValueError(f"missing Ghidra analyzeHeadless: {executable}")
    item = evidence(db, analysis_id)
    manifest = seeds(db, item)
    # Hash processor definitions and native decompiler too, not just its version string.
    runtime_files = [home / "Ghidra/application.properties"]
    runtime_files += sorted((home / "Ghidra/Extensions/SPCdra").rglob("*.sla"))
    runtime_files += sorted((home / "Ghidra/Extensions/SPCdra").rglob("*.cspec"))
    runtime_files += sorted((home / "Ghidra/Extensions/SPCdra").rglob("*.pspec"))
    runtime_files += sorted((home / "Ghidra/Extensions/SPCdra").rglob("*.ldefs"))
    native = home / "Ghidra/Features/Decompiler/os/mac_x86_64/decompile"
    if len(runtime_files) < 6 or not native.is_file():
        raise ValueError("SPCdra languages or native macOS decompiler are missing")
    runtime_files.append(native)
    config = {"seed_sha256": archive.digest(archive.encoded(manifest).encode()),
              "script_sha256": archive.digest(SCRIPT.read_bytes()),
              "runner_sha256": archive.digest(Path(__file__).read_bytes()),
              "instruction_lengths_sha256": archive.digest(Path(archive.spc700.__file__).read_bytes()),
              "runtime": {str(p.relative_to(home)): archive.digest(p.read_bytes()) for p in runtime_files},
              "max_functions": max_functions, "timeout": timeout}
    key = archive.digest(archive.encoded(config).encode())
    case = output / key
    case.mkdir(parents=True, exist_ok=True)
    result_path = case / "result.json"
    if result_path.exists():
        cached = json.loads(result_path.read_text())
        if cached.get("status") == "complete" and cached.get("provenance") == config:
            validate_static(cached, manifest)
            return {**cached, "source_warnings": item["source_warnings"],
                    "resumed": True, "result_path": str(result_path.resolve())}
    (case / "aram.bin").write_bytes(item["ram"])
    (case / "seeds.json").write_text(archive.encoded(manifest) + "\n")
    raw = case / "ghidra.json"
    raw.unlink(missing_ok=True)
    with tempfile.TemporaryDirectory(prefix="spc-ghidra-") as project:
        command = [str(executable), project, "spc", "-import", str((case / "aram.bin").resolve()),
                   "-loader", "BinaryLoader", "-processor", LANGUAGE, "-cspec", "default",
                   "-loader-baseAddr", "0", "-noanalysis", "-max-cpu", "1",
                   "-scriptPath", str(SCRIPT.parent.resolve()), "-postScript", SCRIPT.name,
                   str((case / "seeds.json").resolve()), str(raw.resolve()), str(max_functions),
                   "-deleteProject"]
        try:
            process = subprocess.run(command, capture_output=True, text=True, timeout=timeout,
                                     env=os.environ.copy())
            (case / "headless.log").write_text(process.stdout + process.stderr)
            if (archive.digest(SCRIPT.read_bytes()) != config["script_sha256"] or
                    archive.digest(Path(__file__).read_bytes()) != config["runner_sha256"] or
                    archive.digest(Path(archive.spc700.__file__).read_bytes()) !=
                    config["instruction_lengths_sha256"] or
                    any(archive.digest(p.read_bytes()) != config["runtime"][str(p.relative_to(home))]
                        for p in runtime_files)):
                raise ValueError("Ghidra implementation changed during analysis; result rejected")
            if process.returncode or not raw.exists():
                raise ValueError(f"Ghidra exit {process.returncode} or missing result; see {case}/headless.log")
            result = json.loads(raw.read_text())
            validate_static(result, manifest)
            result.update(provenance=config, source_warnings=item["source_warnings"])
            result_path.write_text(json.dumps(result, indent=2) + "\n")
        except (OSError, subprocess.TimeoutExpired, ValueError) as exc:
            result_path.write_text(json.dumps({"status": "error", "error": str(exc),
                                              "provenance": config, "control_authorized": False}) + "\n")
            raise
    if result["status"] != "complete":
        raise ValueError(f"partial Ghidra analysis; inspect {result_path}")
    return {**result, "resumed": False, "result_path": str(result_path.resolve())}


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    group = commands.add_parser("cluster")
    group.add_argument("--config-sha256", required=True)
    group.add_argument("--min-shared", type=int, default=128)
    group.add_argument("--overlap", type=float, default=0.8)
    static = commands.add_parser("ghidra")
    static.add_argument("--analysis-id", type=int, nargs="+", required=True)
    static.add_argument("--ghidra-home", type=Path, required=True)
    static.add_argument("--work", type=Path, required=True)
    static.add_argument("--timeout", type=float, default=180)
    static.add_argument("--max-functions", type=int, default=32)
    for command in (group, static):
        command.add_argument("--db", type=Path, required=True)
        command.add_argument("--out", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        with closing(read_archive(args.db)) as db:
            if args.command == "cluster":
                result = cluster(db, args.config_sha256, args.min_shared, args.overlap)
                success = not result["excluded_analyses"]
            else:
                results = []
                for analysis_id in args.analysis_id:
                    try:
                        results.append(ghidra(db, analysis_id, args.ghidra_home, args.work,
                                              timeout=args.timeout, max_functions=args.max_functions))
                    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
                        print(f"ERROR analysis={analysis_id}: {exc}", file=sys.stderr)
                        results.append({"analysis_id": analysis_id, "status": "error",
                                        "error": str(exc), "control_authorized": False})
                result = {"analyses": results, "control_authorized": False}
                success = all(r["status"] == "complete" for r in results)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(result, indent=2) + "\n")
        print(f"{args.command}: saved {args.out}; authorized controls: none")
        return 0 if success else 1
    except (OSError, ValueError, sqlite3.Error) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
