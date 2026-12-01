# CLAUDE.md

Instructions for AI agents working in this repository.

## The job

Build `clinic_daily_metrics`: one row per clinic per appointment date, as defined in `README.md`. `python run.py` must write `output/clinic_daily_metrics.csv`. The assessors run it on a different dataset with the same columns, on a machine set to UTC.

## Rules that are easy to get wrong

- **Dates are clinic-local.** `appointment_date` is the date on the clinic's calendar. Convert `appointment_start` (UTC) with the clinic's IANA timezone before casting to a date. Adelaide is UTC+9:30 or +10:30, and daylight saving changes inside the data.
- **Every data dictionary rule has a test.** See the table in NOTES.md; add a test when the dictionary gains a rule.
- **A bad row must never stop the run.** Quarantine or exclude it with a warning test. Use `error` only for checks that prove the output wrong.
- **Order events by `occurred_at`, never `ingested_at`.** Events can arrive weeks late. Use `ingested_at` only to break ties.
- **The feed redelivers events with a new `event_id`.** Treat events with the same booking, type, `occurred_at` and `appointment_start` as one event.
- **Count each booking once,** on the date of its latest appointment time.
- **No patient identifiers in any mart.** `patient_id` may exist in staging and `fct_bookings` only.
- **Nothing hard-coded to this data:** no clinic IDs, dates or counts in SQL. Per-clinic marts are generated from `dim_clinic` at run time.

## Layers

| Layer | Folder | Contains |
| --- | --- | --- |
| Sources | `models/staging/_sources.yml` | Raw CSVs, declared only |
| Staging | `models/staging` | Typed, trimmed, deduplicated rows. One model per source. |
| Core | `models/core` | Kimball dimensions and facts: `dim_clinic`, `fct_bookings` |
| Marts | `models/marts` | Data products. `clinic_daily_metrics` for the network; per-clinic copies in `clinic_<id>` schemas, built by a post-hook on `clinic_mart_manifest` (`macros/clinic_marts.sql`) |

## Working agreement

- Profile the data before writing a rule, and put the query result in the commit message or NOTES.md.
- Every data quirk the model handles gets a dbt test. Use `severity: warn` for row-level problems and `error` only for checks that prove the mart is wrong (grain, reconciliation, isolation, privacy).
- After any change to business logic, run all four and report the results honestly:
  ```bash
  python run.py
  python check_output.py
  python scripts/verify_metrics.py   # independent recount in plain Python
  python scripts/run_negative_tests.py   # proves the safety and rule tests fail when they should
  ```
- If you change a rule in SQL, change it in `scripts/verify_metrics.py` too, and record the decision in NOTES.md.
- Commit in small steps with messages that say why.
- Ask before adding dependencies. The project runs offline with the packages in `requirements.txt`.
