#!/usr/bin/env python3
"""Recount clinic_daily_metrics from the raw CSVs, independently of dbt.

This re-implements the business rules in plain Python (standard library only)
and compares the result with output/clinic_daily_metrics.csv, cell by cell.
Two implementations agreeing is much stronger evidence than one implementation
passing its own tests.

Run after `python run.py`:  python scripts/verify_metrics.py
"""
import csv
import sys
from collections import defaultdict
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parent.parent
OUTCOMES = {"cancelled", "arrived", "no_show"}


def ts(value: str):
    return datetime.fromisoformat(value.replace("Z", "+00:00")) if value else None


def expected_metrics():
    with open(ROOT / "data" / "clinics.csv", newline="") as f:
        tz = {r["clinic_id"].strip(): ZoneInfo(r["timezone"].strip()) for r in csv.DictReader(f)}

    # Deduplicate redelivered events on their payload, keeping the first received.
    events = {}
    with open(ROOT / "data" / "booking_events.csv", newline="") as f:
        for r in csv.DictReader(f):
            key = (r["booking_id"], r["event_type"].strip().lower(), r["occurred_at"], r["appointment_start"])
            if key not in events or ts(r["ingested_at"]) < ts(events[key]["ingested_at"]):
                events[key] = r

    bookings = defaultdict(list)
    for (booking_id, event_type, *_), r in events.items():
        bookings[booking_id].append((event_type, r))

    groups = defaultdict(lambda: {"total": 0, "cancelled": 0, "arrived": 0, "no_show": 0, "lead": []})
    for evs in bookings.values():
        order = lambda e: (ts(e[1]["occurred_at"]), ts(e[1]["ingested_at"]), e[1]["event_id"])
        evs.sort(key=order)
        clinic = evs[0][1]["clinic_id"].strip()
        schedule = [e for e in evs if e[0] in ("booked", "rescheduled") and e[1]["appointment_start"]]
        if clinic not in tz or not schedule:
            continue
        appt = ts(schedule[-1][1]["appointment_start"])
        outcomes = [e[0] for e in evs if e[0] in OUTCOMES]
        booked = [ts(e[1]["occurred_at"]) for e in evs if e[0] == "booked"]

        g = groups[(clinic, appt.astimezone(tz[clinic]).date().isoformat())]
        g["total"] += 1
        if outcomes:
            last = [e for e in evs if e[0] in OUTCOMES][-1]
            outcome = last[0]
            # A cancellation after the appointment started counts as a no-show.
            if outcome == "cancelled" and ts(last[1]["occurred_at"]) > appt:
                outcome = "no_show"
            g[outcome] += 1
        if booked:
            g["lead"].append((appt - min(booked)).total_seconds() / 86400)

    result = {}
    for key, g in groups.items():
        seen = g["arrived"] + g["no_show"]
        result[key] = {
            "total_bookings": g["total"],
            "cancelled": g["cancelled"],
            "attended": g["arrived"],
            "no_shows": g["no_show"],
            "no_show_rate": g["no_show"] / seen if seen else None,
            "avg_lead_time_days": sum(g["lead"]) / len(g["lead"]) if g["lead"] else None,
        }
    return result


def main() -> int:
    expected = expected_metrics()
    with open(ROOT / "output" / "clinic_daily_metrics.csv", newline="") as f:
        actual = {(r["clinic_id"], r["appointment_date"]): r for r in csv.DictReader(f)}

    problems = []
    for key in sorted(set(expected) | set(actual)):
        if key not in actual:
            problems.append(f"{key}: missing from output")
            continue
        if key not in expected:
            problems.append(f"{key}: unexpected row in output")
            continue
        e, a = expected[key], actual[key]
        for col in ("total_bookings", "cancelled", "attended", "no_shows"):
            if int(a[col]) != e[col]:
                problems.append(f"{key} {col}: output {a[col]}, expected {e[col]}")
        for col, tol in (("no_show_rate", 0.00006), ("avg_lead_time_days", 0.006)):
            if e[col] is None or a[col] == "":
                if (e[col] is None) != (a[col] == ""):
                    problems.append(f"{key} {col}: output {a[col]!r}, expected {e[col]!r}")
            elif abs(float(a[col]) - e[col]) > tol:
                problems.append(f"{key} {col}: output {a[col]}, expected {e[col]:.4f}")

    print(f"Compared {len(actual)} output rows with {len(expected)} independently recounted rows.")
    for p in problems[:20]:
        print("  MISMATCH", p)
    if problems:
        print(f"{len(problems)} mismatch(es).")
        return 1
    print("All rows match.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
