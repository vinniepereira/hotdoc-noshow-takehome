#!/usr/bin/env python3
"""Build the pipeline and write output/clinic_daily_metrics.csv.

This is the one command we run when we assess your submission, on a machine
set to UTC, against a different dataset with the same shape. Change anything
you like, as long as `python run.py` still reads from data/ and writes that file.
"""
import os
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
PROJECT = ROOT / "dbt_project"
WAREHOUSE = PROJECT / "warehouse.duckdb"
OUTPUT = ROOT / "output" / "clinic_daily_metrics.csv"


def main() -> int:
    os.environ["TZ"] = "UTC"
    if hasattr(time, "tzset"):
        time.tzset()

    # Start from a clean warehouse every time, like a fresh clone would.
    for f in PROJECT.glob("warehouse.duckdb*"):
        f.unlink()

    if OUTPUT.exists():
        OUTPUT.unlink()  # never leave a stale file behind from an earlier run

    build = subprocess.run(
        [sys.executable, "-m", "dbt.cli.main", "build",
         "--project-dir", str(PROJECT), "--profiles-dir", str(PROJECT)],
        cwd=PROJECT,
    )

    import duckdb

    if not WAREHOUSE.exists():
        print("\ndbt build failed before creating the warehouse. See the log above.", file=sys.stderr)
        return 1
    con = duckdb.connect(str(WAREHOUSE), read_only=True)
    built = con.sql(
        "select count(*) from information_schema.tables "
        "where table_schema = 'main' and table_name = 'clinic_daily_metrics'"
    ).fetchall()[0][0]
    if not built:
        con.close()
        print("\nclinic_daily_metrics was not built. See the log above.", file=sys.stderr)
        return 1

    # The model keeps full precision; round only for the file.
    OUTPUT.parent.mkdir(exist_ok=True)
    con.sql(
        "copy (select clinic_id, appointment_date, total_bookings, cancelled, attended, no_shows, "
        "round(no_show_rate, 4) as no_show_rate, round(avg_lead_time_days, 2) as avg_lead_time_days "
        "from clinic_daily_metrics order by clinic_id, appointment_date) "
        f"to '{OUTPUT.as_posix()}' (header, delimiter ',')"
    )
    rows = con.sql("select count(*) from clinic_daily_metrics").fetchall()[0][0]
    con.close()
    print(f"\nWrote {rows} rows to {OUTPUT.relative_to(ROOT)}")

    if build.returncode != 0:
        # The graded output is written, but something else failed (a test on
        # the marts, or the per-clinic sharing marts). Say so loudly.
        print("\nWARNING: dbt build reported errors (see the log above). "
              "The CSV was still written from the built model.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
