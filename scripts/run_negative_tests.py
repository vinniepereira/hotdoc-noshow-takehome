#!/usr/bin/env python3
"""Prove the safety tests catch what they claim to catch.

A test that has never failed proves little. Each scenario below breaks a freshly
built warehouse on purpose (a leaked row, a dropped row, an extra clinic
schema, a patient column) and checks that the matching dbt test fails. A last
scenario runs the whole pipeline on a copy of the data with planted edge cases
and checks that the build passes and the independent recount still matches.

Run from the repository root:  python scripts/run_negative_tests.py
"""
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import duckdb

ROOT = Path(__file__).resolve().parent.parent
PROJECT = ROOT / "dbt_project"
WAREHOUSE = PROJECT / "warehouse.duckdb"

SCENARIOS = [
    (
        "Row from clinic C002 leaked into clinic C001's mart",
        ["insert into clinic_c001.clinic_daily_metrics select * from clinic_c002.clinic_daily_metrics limit 1"],
        ["clinic_marts_contain_only_their_clinic", "clinic_marts_reconcile_to_network_mart"],
    ),
    (
        "Row dropped from clinic C005's mart",
        ["delete from clinic_c005.clinic_daily_metrics where appointment_date = "
         "(select min(appointment_date) from clinic_c005.clinic_daily_metrics)"],
        ["clinic_marts_reconcile_to_network_mart"],
    ),
    (
        "Mart schema exists for a clinic that isn't in clinics.csv",
        ["create schema clinic_c777",
         "create table clinic_c777.clinic_daily_metrics as select * from main.clinic_daily_metrics limit 1"],
        ["clinic_marts_one_per_known_clinic"],
    ),
    (
        "Patient identifier column added to a clinic mart",
        ["alter table clinic_c003.clinic_daily_metrics add column patient_id varchar"],
        ["marts_contain_no_patient_identifiers"],
    ),
]

EDGE_CASE_EVENTS = """\
neg1,bk_neg_nobook,C001,,rescheduled,2026-03-10T00:00:00Z,2026-03-10T00:01:00Z,2026-03-12T13:30:00Z
neg2,bk_neg_nobook,C001,,arrived,2026-03-12T13:35:00Z,2026-03-12T13:36:00Z,
neg3,bk_neg_conflict,C004,pt_neg,booked,2026-03-01T00:00:00Z,2026-03-01T00:00:01Z,2026-03-20T14:45:00Z
neg4,bk_neg_conflict,C004,,cancelled,2026-03-20T10:00:00Z,2026-03-20T10:00:01Z,
neg5,bk_neg_conflict,C004,,ARRIVED ,2026-03-20T15:00:00Z,2026-03-20T15:00:01Z,
neg6,bk_neg_latecancel,C010,pt_neg2,booked,2026-03-01T00:00:00Z,2026-03-01T00:00:01Z,2026-03-25T02:00:00Z
neg7,bk_neg_latecancel,C010,,cancelled,2026-03-25T03:00:00Z,2026-03-25T03:00:01Z,
"""
EDGE_CASE_CLINIC = "C013,Empty Clinic,Hobart,TAS,Australia/Hobart\n"


def build(root: Path) -> None:
    result = subprocess.run([sys.executable, "run.py"], cwd=root, capture_output=True, text=True)
    if result.returncode != 0:
        print(result.stdout[-3000:], result.stderr[-3000:])
        raise SystemExit("Build failed")


def failing_tests(selection: list[str]) -> set[str]:
    result = subprocess.run(
        [sys.executable, "-m", "dbt.cli.main", "test", "--select", *selection,
         "--project-dir", str(PROJECT), "--profiles-dir", str(PROJECT)],
        cwd=PROJECT, capture_output=True, text=True,
    )
    return {name for name in selection
            if any(name in line and ("FAIL" in line or "ERROR" in line) for line in result.stdout.splitlines())}


def main() -> int:
    problems = 0
    for title, statements, expected in SCENARIOS:
        build(ROOT)
        con = duckdb.connect(str(WAREHOUSE))
        for sql in statements:
            con.execute(sql)
        con.close()
        failed = failing_tests(expected)
        for name in expected:
            ok = name in failed
            problems += not ok
            print(f"  {'ok  ' if ok else 'MISS'}  {title}: {name} {'failed as expected' if ok else 'DID NOT FAIL'}")

    with tempfile.TemporaryDirectory() as tmp:
        copy = Path(tmp) / "repo"
        shutil.copytree(ROOT, copy, ignore=shutil.ignore_patterns(".git", ".venv", "output", "target", "logs",
                                                                  "warehouse.duckdb*"))
        with open(copy / "data" / "booking_events.csv", "a") as f:
            f.write(EDGE_CASE_EVENTS)
        with open(copy / "data" / "clinics.csv", "a") as f:
            f.write(EDGE_CASE_CLINIC)
        build(copy)
        recount = subprocess.run([sys.executable, "scripts/verify_metrics.py"], cwd=copy,
                                 capture_output=True, text=True)
        ok = recount.returncode == 0
        problems += not ok
        print(f"  {'ok  ' if ok else 'MISS'}  Edge-case dataset builds and recount matches: "
              f"{recount.stdout.strip().splitlines()[-1]}")

    build(ROOT)  # leave a clean warehouse behind
    print(f"\n{'All negative tests behaved as expected.' if not problems else f'{problems} problem(s).'}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
