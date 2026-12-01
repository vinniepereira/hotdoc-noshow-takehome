#!/usr/bin/env python3
"""Prove the safety tests catch what they claim to catch.

A test that has never failed proves little. Each scenario below breaks a freshly
built warehouse on purpose (a leaked row, a dropped row, an extra clinic
schema, a patient column) and checks that the matching dbt test fails. Then it runs
the whole pipeline on a copy of the data with planted edge cases, and finally
one-row probes that each break a data dictionary rule: every run must still
write the CSV, the recount must match, and the matching test must warn.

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
neg8,bk_neg_startsrescheduled,C001,,rescheduled,2026-03-10T12:00:00Z,2026-03-10T12:01:00Z,2026-03-13T04:00:00Z
neg9,bk_neg_afteroutcome,C001,pt_neg9,booked,2026-03-10T13:00:00Z,2026-03-10T13:01:00Z,2026-03-13T05:00:00Z
neg10,bk_neg_afteroutcome,C001,,arrived,2026-03-13T05:05:00Z,2026-03-13T05:06:00Z,
neg11,bk_neg_afteroutcome,C001,,rescheduled,2026-03-14T00:00:00Z,2026-03-14T00:01:00Z,2026-03-15T05:00:00Z
"""
# Lifecycle rules in the core layer are warnings, so they are checked in the
# edge-case build, which must still pass.
LIFECYCLE_TESTS = ["accepted_values_fct_bookings_first_event_type", "has_events_after_outcome"]
EDGE_CASE_CLINIC = "C013,Empty Clinic,Hobart,TAS,Australia/Hobart\n"

# One-row probes. Each breaks one rule in a copy of the data. The run must
# still write the CSV, the recount must still match, and the named test must
# warn. (event rows, clinic rows, test that must warn)
B = "2026-03-10T00:00:00Z"
PROBES = [
    ("Booked event with no patient_id",
     f"p1,bk_p1,C001,,booked,{B},{B},2026-03-12T01:00:00Z\n", "", "patient_id_set_on_booked_events"),
    ("Arrived event carrying a patient and an appointment time",
     f"p2,bk_p2,C001,pt_p2,booked,{B},{B},2026-03-12T01:00:00Z\n"
     "p2b,bk_p2,C001,pt_p2,arrived,2026-03-12T01:05:00Z,2026-03-12T01:06:00Z,2026-03-12T01:00:00Z\n",
     "", "patient_id_only_on_booked_events"),
    ("Same event_id on two different events",
     f"p3,bk_p3,C001,pt_p3,booked,{B},{B},2026-03-12T01:00:00Z\n"
     f"p3,bk_p3b,C001,pt_p3b,booked,{B},{B},2026-03-12T02:00:00Z\n", "", "unique_stg_booking_events_event_id"),
    ("Empty occurred_at",
     f"p4,bk_p4,C001,pt_p4,booked,,{B},2026-03-12T01:00:00Z\n", "", "no_rejected_events"),
    ("Empty ingested_at",
     f"p5,bk_p5,C001,pt_p5,booked,{B},,2026-03-12T01:00:00Z\n", "", "not_null_stg_booking_events_ingested_at"),
    ("Unparseable timestamp",
     f"p6,bk_p6,C001,pt_p6,booked,not-a-date,{B},2026-03-12T01:00:00Z\n", "", "no_rejected_events"),
    ("Timestamp with no Z suffix",
     f"p7,bk_p7,C001,pt_p7,booked,2026-03-10 09:00:00,{B},2026-03-12T01:00:00Z\n", "",
     "source_timestamps_are_utc_iso8601"),
    ("Event received before it happened",
     f"p8,bk_p8,C001,pt_p8,booked,2026-03-10T10:00:00Z,{B},2026-03-12T01:00:00Z\n", "", "ingested_after_occurred"),
    ("Event ingested weeks after the rest of the feed",
     "p9,bk_p9,C001,pt_p9,booked,2026-06-01T00:00:00Z,2026-06-01T00:01:00Z,2026-06-02T00:00:00Z\n", "",
     "days_with_no_ingested_events"),
    ("Clinic with a blank timezone",
     f"p10,bk_p10,C015,pt_p10,booked,{B},{B},2026-03-12T01:00:00Z\n", "C015,Blank Tz Clinic,Hobart,TAS,\n",
     "clinic_timezones_are_valid"),
    ("Clinic with a misspelt timezone",
     f"p11,bk_p11,C016,pt_p11,booked,{B},{B},2026-03-12T01:00:00Z\n", "C016,Bad Tz Clinic,Hobart,TAS,Australia/Atlantis\n",
     "clinic_timezones_are_valid"),
    ("Clinic with state XX",
     "", "C017,Bad State Clinic,Nowhere,XX,Australia/Hobart\n", "accepted_values_stg_clinics_state"),
    ("Clinic listed twice",
     "", "C001,Lyrebird Hollow Medical,Melbourne,VIC,Australia/Melbourne\n", "source_clinic_ids_are_unique"),
    ("Clinic ID with a hyphen",
     f"p14,bk_p14,C-013,pt_p14,booked,{B},{B},2026-03-12T01:00:00Z\n", "C-013,Hyphen Clinic,Hobart,TAS,Australia/Hobart\n",
     None),
    ("Two clinic IDs that map to the same schema name",
     f"p15,bk_p15,C-018,pt_p15,booked,{B},{B},2026-03-12T01:00:00Z\n"
     f"p15b,bk_p15b,C_018,pt_p15b,booked,{B},{B},2026-03-12T02:00:00Z\n",
     "C-018,Hyphen Clinic,Hobart,TAS,Australia/Hobart\nC_018,Underscore Clinic,Hobart,TAS,Australia/Hobart\n",
     "known_clinics_are_shareable"),
    ("Lower-case clinic ID in events",
     f"p16,bk_p16,c002,pt_p16,booked,{B},{B},2026-03-12T01:00:00Z\n", "", None),
    ("Clinic ID containing a quote",
     f"p17,bk_p17,C'19,pt_p17,booked,{B},{B},2026-03-12T01:00:00Z\n", "C'19,Quote Clinic,Hobart,TAS,Australia/Hobart\n",
     None),
]


def build(root: Path) -> str:
    result = subprocess.run([sys.executable, "run.py"], cwd=root, capture_output=True, text=True)
    if result.returncode != 0:
        print(result.stdout[-3000:], result.stderr[-3000:])
        raise SystemExit("Build failed")
    return result.stdout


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
        output = build(copy).splitlines()
        for name in LIFECYCLE_TESTS:
            ok = any(name in line and "WARN " in line for line in output)
            problems += not ok
            print(f"  {'ok  ' if ok else 'MISS'}  Lifecycle rule broken: {name} {'flagged as expected' if ok else 'NOT FLAGGED'}")
        recount = subprocess.run([sys.executable, "scripts/verify_metrics.py"], cwd=copy,
                                 capture_output=True, text=True)
        ok = recount.returncode == 0
        problems += not ok
        print(f"  {'ok  ' if ok else 'MISS'}  Edge-case dataset builds and recount matches: "
              f"{recount.stdout.strip().splitlines()[-1]}")

    for title, event_rows, clinic_rows, warning in PROBES:
        with tempfile.TemporaryDirectory() as tmp:
            copy = Path(tmp) / "repo"
            shutil.copytree(ROOT, copy, ignore=shutil.ignore_patterns(".git", ".venv", "output", "target", "logs",
                                                                      "warehouse.duckdb*"))
            with open(copy / "data" / "booking_events.csv", "a") as f:
                f.write(event_rows)
            with open(copy / "data" / "clinics.csv", "a") as f:
                f.write(clinic_rows)
            run = subprocess.run([sys.executable, "run.py"], cwd=copy, capture_output=True, text=True)
            wrote = run.returncode == 0 and (copy / "output" / "clinic_daily_metrics.csv").exists()
            recount = subprocess.run([sys.executable, "scripts/verify_metrics.py"], cwd=copy,
                                     capture_output=True, text=True).returncode == 0 if wrote else False
            warned = warning is None or any(warning in line and "WARN " in line for line in run.stdout.splitlines())
            ok = wrote and recount and warned
            problems += not ok
            detail = "CSV written, recount matches" + (f", {warning} warned" if warning else "")
            if not ok:
                detail = f"CSV written={wrote}, recount matches={recount}, warning fired={warned}"
            print(f"  {'ok  ' if ok else 'MISS'}  Probe: {title}: {detail}")

    build(ROOT)  # leave a clean warehouse behind
    print(f"\n{'All negative tests behaved as expected.' if not problems else f'{problems} problem(s).'}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
