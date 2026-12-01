# Notes

## How I approached it

I profiled the event feed before writing any SQL, wrote each finding down as a rule, and gave every rule a test. Claude Code did most of the typing; I set the design, reviewed each decision, and checked the numbers against a second implementation.

The project follows Kimball dimensional modelling in four layers:

| Layer | Models | Purpose |
| --- | --- | --- |
| Sources | `_sources.yml` | The two CSVs, declared only |
| Staging | `stg_clinics`, `stg_booking_events` | Typed, trimmed, deduplicated rows |
| Core | `dim_clinic`, `fct_bookings` | Clinic dimension, and an accumulating snapshot fact with one row per booking |
| Marts | `clinic_daily_metrics`, plus `clinic_<id>.clinic_daily_metrics` | The network product mart, and one sharing mart per clinic |

`fct_bookings` does the hard work once: it turns a stream of events into the current state of each booking. The mart then only groups and counts, which makes it easy to change when the requirements move.

### Per-clinic marts

Clinics should see only their own numbers. I chose one physical mart per clinic, each in its own schema. In BigQuery that becomes one dataset per clinic, shared through Analytics Hub, which is BigQuery's equivalent of a Snowflake data share and works at dataset level.

- A post-hook on `clinic_daily_metrics` reads the clinic list from `dim_clinic` at run time and creates `clinic_<id>.clinic_daily_metrics` for each known clinic. A new clinic gets a mart on the next run without a code change, and a clinic that leaves has its schema dropped.
- Each clinic mart keeps `clinic_id`, so tests can prove isolation:
  - `clinic_marts_contain_only_their_clinic`: every row belongs to the mart's clinic.
  - `clinic_marts_reconcile_to_network_mart`: the clinic marts stacked together equal the network mart for known clinics.
  - `clinic_marts_one_per_known_clinic`: no clinic is missing a mart, and no mart exists for an unknown clinic.
  - `marts_contain_no_patient_identifiers`: checks the live schemas for any patient column.
- I proved the tests work by planting a leaked row, an extra schema, a dropped row and a `patient_id` column in a built warehouse. Each test failed as expected.

The alternative is one shared table with BigQuery row-level access policies. It avoids N copies of the data and fails closed when a user has no matching policy. I still prefer physical separation for data that leaves HotDoc: the access boundary is a whole dataset that an auditor can inspect, and a policy mistake on a shared table exposes every clinic at once. Both options grow with clinic count, so either one needs full automation.

The post-hook sits outside dbt's lineage graph, which is the cost of generating relations dynamically. The singular tests above cover that.

## Judgement calls and assumptions

| Situation in the data | Count in this dataset | What I did |
| --- | --- | --- |
| Appointment times are UTC, but the date must be the clinic's | 2,539 of 16,225 bookings (15.6%) fall on a different date in local time than in UTC | Convert with the clinic's IANA timezone before taking the date. Handles Adelaide's half-hour offset and the end of daylight saving on 5 April 2026. |
| The feed redelivers events with a new `event_id` and later `ingested_at` | 166 extra copies, across booked, rescheduled and outcome events | Deduplicate on booking, event type, `occurred_at` and `appointment_start`, keeping the first copy received. Monitored by a warning test. |
| Events arrive late | 1,120 events more than 24 hours late; some `booked` events 35 days late | Order by `occurred_at`. Ordering by `ingested_at` would pick the wrong latest reschedule for 319 bookings. |
| Rescheduled bookings | 3,231 bookings rescheduled at least once | The booking counts once, on the date of its latest appointment time. |
| More than one outcome for a booking | None after deduplication | Keep the latest by `occurred_at`. A warning test flags conflicts. |
| Bookings with no outcome | 198, all at least a day past their appointment | Count them in `total_bookings` only. They are left out of the no-show rate denominator. A warning test lists them as probable missing events. |
| Clinic `C999` is in events but not in `clinics.csv` | 48 bookings | Kept in `fct_bookings` as an "unknown clinic" row in `dim_clinic`. Left out of the marts, because without a timezone there is no correct local date and no clinic to share with. |
| Cancellations recorded after the appointment started | 171 bookings, up to 3 hours after the start | Counted as cancelled, as the data says. If these are no-shows recorded as cancellations, the network no-show rate would be about 8.0% instead of 6.9%. The product team should decide. |
| Lead time | | Days from the first `booked` event to the latest appointment time, averaged over every booking on that date, including cancelled and open ones. A booking with no `booked` event has no lead time and is left out of the average. |
| `patient_id` | | Kept in staging and `fct_bookings` for future analysis. It never reaches a mart, and a test enforces that. |

Known, handled quirks are `warn` tests so a messy feed still builds but stays visible. Contract breaks, such as a duplicate key or counts that don't add up, are `error` tests.

## Where the AI got it wrong, and how I caught it

- **Late-event count.** The first profile used pandas `.dt.days > 1`, which counts events two or more whole days late, and reported 782. Re-profiling in DuckDB with a 24-hour interval gave 1,120.
- **The unknown clinic.** The first plan said `C999` would stay in the network mart. It can't: the clinic has no timezone, so its bookings have no correct local date. It now sits in the core layer as an unknown member and is excluded from the marts.
- **Duplicates read as conflicts.** The first profile reported 84 bookings with two `booked` events and 73 with two outcomes, which looked like conflicting lifecycles. Comparing payloads showed every case was a redelivery of the same event. The model still handles real conflicts, and I tested that with planted rows.
- **dbt wiring.** The custom `expression_is_true` test didn't accept the `column_name` argument dbt passes, and the post-hook and isolation tests needed `depends_on` hints because their `ref` calls run inside macros. dbt's own errors caught both.

## How I checked the numbers

- `check_output.py` passes.
- `scripts/verify_metrics.py` recounts every metric from the raw CSVs in plain Python, with no dbt or DuckDB, and compares all 536 rows cell by cell. All rows match.
- 43 dbt tests run on every build: grain, keys, accepted values, count consistency, no-show rate bounds, a reconciliation from `fct_bookings` to the mart, clinic isolation and patient privacy.
- I ran the pipeline on a modified copy of the data with an uppercase event type, a booking with no `booked` event, a conflicting cancel-then-arrive booking, an Adelaide appointment near midnight, and a clinic with no bookings. The build passed, the expected warnings fired, and the recount still matched.
- I checked a daylight-saving case by hand: an appointment at 22:45 UTC on 5 April 2026 at an Adelaide clinic is 08:15 on 6 April local time, and the model dates it 6 April.

## What I'd do with another hour

- Agree the late-cancellation rule with the product team, since it moves the network no-show rate by about a percentage point.
- Add dbt unit tests with small fixed fixtures for each business rule, so a rule change fails a named test.
- Plan for incremental loads. Events arrive up to 35 days late, so an incremental model needs a lookback window of at least that, and recent days' figures will change after publication. Clinics should be told that.
- Add source freshness checks and alerting on the warning tests' counts, so a sudden rise in redeliveries or missing outcomes pages someone.
- For BigQuery: create the per-clinic datasets and Analytics Hub listings in Terraform, with the dbt macro filling them, and run `dbt build` in CI on every pull request.
