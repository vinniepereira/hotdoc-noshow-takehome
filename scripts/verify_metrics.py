#!/usr/bin/env python3
"""Recount clinic_daily_metrics from the raw CSVs, independently of dbt.

This re-implements the business rules in plain Python (standard library only) and compares the result with
output/clinic_daily_metrics.csv, cell by cell. It proves the SQL implements
the rules as written. It can't prove the rules are the right reading of the
brief, because it was written from the same reading.

Run after `python run.py`:  python scripts/verify_metrics.py
"""
import csv
import sys
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

ROOT = Path(__file__).resolve().parent.parent
OUTCOMES = {"cancelled", "arrived", "no_show"}


def ts(value):
    """Parse an ISO 8601 timestamp, or return None if it's missing or malformed."""
    value = (value or "").strip()
    if not value:
        return None
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    return parsed if parsed.tzinfo else parsed.replace(tzinfo=timezone.utc)


def expected_metrics():
    tz = {}
    with open(ROOT / "data" / "clinics.csv", newline="") as f:
        for r in csv.DictReader(f):
            clinic = (r["clinic_id"] or "").strip().upper()
            if not clinic or clinic in tz:
                continue
            try:
                tz[clinic] = ZoneInfo((r["timezone"] or "").strip())
            except (ValueError, ZoneInfoNotFoundError):
                tz[clinic] = None  # invalid timezone: the clinic can't be dated

    # Drop unusable rows, then deduplicate redelivered events on their payload,
    # keeping the first received.
    events = {}
    with open(ROOT / "data" / "booking_events.csv", newline="") as f:
        for r in csv.DictReader(f):
            r = {k: (v or "").strip() for k, v in r.items()}
            r["clinic_id"] = r["clinic_id"].upper()
            r["event_type"] = r["event_type"].lower()
            occurred, appt = ts(r["occurred_at"]), ts(r["appointment_start"])
            if not (r["booking_id"] and r["clinic_id"] and r["event_type"] and occurred):
                continue
            if r["appointment_start"] and appt is None:
                continue
            key = (r["booking_id"], r["event_type"], occurred, appt)
            arrived = ts(r["ingested_at"]) or datetime.max.replace(tzinfo=timezone.utc)
            if key not in events or (arrived, r["event_id"]) < events[key][0]:
                events[key] = ((arrived, r["event_id"]), r)

    bookings = defaultdict(list)
    for (booking_id, event_type, *_), (_, r) in events.items():
        bookings[booking_id].append((event_type, r))

    groups = defaultdict(lambda: {"total": 0, "cancelled": 0, "arrived": 0, "no_show": 0, "lead": []})
    far_future = datetime.max.replace(tzinfo=timezone.utc)
    for evs in bookings.values():
        evs.sort(key=lambda e: (ts(e[1]["occurred_at"]), ts(e[1]["ingested_at"]) or far_future, e[1]["event_id"]))
        clinic = evs[0][1]["clinic_id"]
        schedule = [e for e in evs if e[0] in ("booked", "rescheduled") and e[1]["appointment_start"]]
        if not tz.get(clinic) or not schedule:
            continue
        appt = ts(schedule[-1][1]["appointment_start"])
        booked = [ts(e[1]["occurred_at"]) for e in evs if e[0] == "booked"]

        g = groups[(clinic, appt.astimezone(tz[clinic]).date().isoformat())]
        g["total"] += 1
        outcomes = [e for e in evs if e[0] in OUTCOMES]
        if outcomes:
            outcome = outcomes[-1][0]
            # A cancellation after the appointment started counts as a no-show.
            if outcome == "cancelled" and ts(outcomes[-1][1]["occurred_at"]) > appt:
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
