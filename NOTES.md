# Notes

## Summary

- `python run.py` writes 536 rows for 12 clinics, 2 March to 26 April 2026. The network no-show rate is 8.0%.
- Main judgement calls: dates in each clinic's own timezone; redelivered and late events handled by event time; cancellations after the appointment started counted as no-shows.
- Unconfirmed: the late-cancellation rule (6.9% without it) needs the product team's agreement. Clinic `C999` is missing from `clinics.csv` and is left out.
- A bad row never stops the run: it is quarantined or excluded, and a warning test counts it. Only checks that prove the output wrong fail the build.
- Beyond the brief, by choice: one sharing mart per clinic, a test for every data dictionary rule, freshness checks, and a script that proves the tests catch what they claim to.

## How I approached it

I profiled the event feed before writing any SQL, wrote each finding down as a rule, and gave every rule a test. Claude Code did most of the typing; I set the design, reviewed each decision, and checked the numbers against a second implementation.

The project follows Kimball dimensional modelling in four layers:

| Layer | Models | Purpose |
| --- | --- | --- |
| Sources | `_sources.yml` | The two CSVs, declared only |
| Staging | `stg_clinics`, `base_booking_events`, `stg_booking_events`, `stg_booking_events_rejected` | Typed, trimmed, deduplicated rows; unusable rows quarantined with a reason |
| Core | `dim_clinic`, `fct_bookings` | Clinic dimension, and an accumulating snapshot fact with one row per booking |
| Marts | `clinic_daily_metrics`, `clinic_mart_manifest`, plus `clinic_<id>.clinic_daily_metrics` | The network product mart, the list of shareable clinics, and one sharing mart per clinic |

`fct_bookings` does the hard work once: it turns a stream of events into the current state of each booking. The mart then only groups and counts, which makes it easy to change when the requirements move.

### Per-clinic marts

Clinics should see only their own numbers. I chose one physical mart per clinic, each in its own schema. In BigQuery that becomes one dataset per clinic, shared through Analytics Hub, which is BigQuery's equivalent of a Snowflake data share and works at dataset level.

- A post-hook on `clinic_mart_manifest` reads the shareable clinics from `dim_clinic` at run time and creates `clinic_<id>.clinic_daily_metrics` for each. It is a separate model from `clinic_daily_metrics`, so a sharing problem can't stop the graded output. A new clinic gets a mart on the next run without a code change.
- A clinic is shareable when it is in `clinics.csv`, has a valid timezone, and its schema name is unique. Schema names keep only letters, digits and underscores, so an ID like `C-013` becomes `clinic_c_013`; two IDs that map to the same name get no mart and a warning.
- Offboarding: the macro records the schemas it creates in `clinic_mart_registry` and drops only those, never another schema that happens to match `clinic_*`.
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
| The feed redelivers events with a new `event_id` and later `ingested_at` | 166 extra copies, across booked, rescheduled and outcome events | Two rows are the same event when booking, event type, `occurred_at` and `appointment_start` all match. One copy is kept: the first received (earliest `ingested_at`, then lowest `event_id`). The copies carry identical business data, so the choice only affects which `event_id` survives. `delivery_count` records how many copies arrived, and a warning test counts them. |
| Events arrive late | 1,120 events more than 24 hours late; some `booked` events 35 days late | Order by `occurred_at`, with `ingested_at` only to break ties. Ordering by `ingested_at` would give 482 bookings the wrong appointment time and put 444 of them on the wrong local date. Example: booking `bk_00cdeb932e84ef7b` was moved to 6 April, but that reschedule arrived before an older one moved to 2 April. By arrival order the booking lands on 2 April; the patient arrived on 6 April. |
| Rescheduled bookings | 3,231 bookings rescheduled at least once | The booking counts once, on the date of its latest appointment time. |
| More than one outcome for a booking | None after deduplication | Keep the latest by `occurred_at`. A warning test flags conflicts. |
| Bookings with no outcome | 198, all at least a day past their appointment | Count them in `total_bookings` only. They are left out of the no-show rate denominator. A warning test lists them as probable missing events. |
| Clinic `C999` is in events but not in `clinics.csv` | 48 bookings | Kept in `fct_bookings` as an "unknown clinic" row in `dim_clinic`. Left out of the marts, because without a timezone there is no correct local date and no clinic to share with. The ID looks like a test clinic, but the bookings don't: 43 different patients across 48 bookings, none of them seen at another clinic, with appointments between 9 am and 4 pm Melbourne time on 16 to 19 March. A real clinic missing from the reference file fits the data as well as a test clinic does, so I keep it visible in the core layer instead of deleting it. The rule is generic: any clinic missing from `clinics.csv` is treated the same way, with no ID hard-coded. |
| Cancellations recorded after the appointment started | 171 bookings, from 5 minutes to 3 hours after the start | Counted as no-shows. A patient shouldn't be able to cancel an appointment that has already started, so these point to a booking-app rule that isn't enforced. `recorded_outcome` keeps the original value and a warning test counts them. This moves the network no-show rate from 6.9% to 8.0%. **To confirm with the product team.** |
| Lead time | | Days from the first `booked` event to the latest appointment time, averaged over every booking on that date, including cancelled and open ones. A booking with no `booked` event has no lead time and is left out of the average. |
| `patient_id` | | Kept in staging and `fct_bookings` for future analysis. It never reaches a mart, and a test enforces that. |

A bad row never stops the run. The source is read as text and typed with `try_cast`, so a malformed value becomes null instead of an error. Rows the model can't use (no booking, clinic or event type, or an unparseable event time) go to `stg_booking_events_rejected` with a reason. A clinic with a missing or invalid timezone stays in `dim_clinic` but drops out of the marts. Each case has a warning test. Only checks that prove the output wrong are errors: the grain, counts adding up, the reconciliation from `fct_bookings` to the mart, clinic isolation, and no patient columns. If the build still reports an error after the network mart exists, `run.py` writes the CSV and exits non-zero with a warning.

Clinic IDs are trimmed and upper-cased in both files, so `c002` and `C002` are the same clinic. The model keeps full precision; `run.py` rounds the rate to 4 places and lead time to 2 when it writes the CSV.

### Data dictionary rules as tests

Every rule in the data dictionary has a test. In this dataset they all pass, except where the table above already explains a warning.

| Rule in the data dictionary | Test | Severity |
| --- | --- | --- |
| `clinic_id` is unique | `source_clinic_ids_are_unique` checks the raw file, because staging keeps one row per clinic | warn |
| Every clinic has a name, city and state | `not_null` on each | warn |
| `state` is an Australian state or territory | `accepted_values_stg_clinics_state` | warn |
| `timezone` is an IANA name | `clinic_timezones_are_valid` | warn |
| `event_id` is unique | `unique_stg_booking_events_event_id` | warn |
| `patient_id` is only set on `booked` events | `patient_id_set_on_booked_events` and `patient_id_only_on_booked_events` | warn |
| Timestamps can be read | `no_rejected_events` counts rows quarantined in `stg_booking_events_rejected` | warn |
| `event_type` is one of five values | `accepted_values_stg_booking_events_event_type` | warn |
| Timestamps are UTC, ISO 8601, with a `Z` suffix | `source_timestamps_are_utc_iso8601` checks the raw text, because `try_cast` would silently read a local time as UTC | warn |
| `ingested_at` is when ingestion received the event | `ingested_after_occurred` | warn |
| `appointment_start` is set on `booked` and `rescheduled` events only | `appointment_start_set_on_scheduling_events` and `appointment_start_only_on_scheduling_events` | warn |
| A booking starts with one `booked` event | `first_event_type` accepts only `booked`; `booked_event_count = 1` | warn |
| A booking finishes with one outcome | `distinct_outcome_count <= 1` and `has_events_after_outcome` | warn |
| Every event's clinic is in `clinics.csv` | `relationships` from events to clinics | warn |

### Freshness

The feed has no outages: every day from the first to the last ingestion has events, with a median of 700 a day. The delay is in individual events. Outcome events arrive within minutes (at most 6 hours). About 5% of `booked` and `rescheduled` events arrive more than a day late, spread evenly across clinics and weeks, which points to a systematic path in the booking app, such as an offline sync, and not to an incident. 252 arrived more than 7 days late, and 1,006 bookings had their `booked` event arrive after one of their later events.

| Check | What it catches | How it runs |
| --- | --- | --- |
| Source freshness on `booking_events` (`loaded_at_field: ingested_at`) | The feed stopped: warns after 6 hours with no new events, errors after 24 | `dbt source freshness`, scheduled before each build. It isn't in `run.py`, because this sample stopped in April 2026 and reports STALE by design. |
| `days_with_no_ingested_events` | A whole day missing inside the loaded range | Every build, warn |
| `events_arriving_over_7_days_late` | Events that restate days clinics may already have seen | Every build, warn (252 here) |

## Where the AI got it wrong, and how I caught it

The full session with the agent, including every prompt, decision and tool call, is in [`transcripts/build-session.md`](transcripts/build-session.md). Long tool output is shortened there.

- **Late-event count.** The first profile used pandas `.dt.days > 1`, which counts events two or more whole days late, and reported 782. Re-profiling in DuckDB with a 24-hour interval gave 1,120.
- **The unknown clinic.** The first plan said `C999` would stay in the network mart. It can't: the clinic has no timezone, so its bookings have no correct local date. It now sits in the core layer as an unknown member and is excluded from the marts.
- **Duplicates read as conflicts.** The first profile reported 84 bookings with two `booked` events and 73 with two outcomes, which looked like conflicting lifecycles. Comparing payloads showed every case was a redelivery of the same event. The model still handles real conflicts, and I tested that with planted rows.
- **Late cancellations.** The first build counted the 171 cancellations recorded after the appointment started as cancellations, because that's what the data said. In review I judged them a business-rule problem: patients shouldn't be able to cancel after the start, so they're now no-shows. The AI applied the data literally and didn't question whether the event itself made sense.
- **Size of the late-event problem.** The first notes said ordering by `ingested_at` would misdate 319 bookings. That number compared only `rescheduled` events and ignored `booked` events that arrived late. Including both, 482 bookings get the wrong appointment time and 444 land on the wrong local date. I caught it when I asked for worked examples.
- **Lifecycle tests that never ran.** The first version of the rule-breaking test put lifecycle violations in the same dataset as a `booked` event with no patient. That error made dbt skip the core models, so the lifecycle tests never ran and the script reported them as missed. The fix was to test them in a dataset that builds.
- **One bad row stopped the whole run.** I designed row-level checks as errors ("bad data stops before it reaches a clinic"). An independent review added one bad row at a time to a copy of the data, and 8 of 9 probes produced no CSV at all: a `booked` event with no patient, a duplicate `event_id`, an empty or unparseable timestamp, a blank or misspelt timezone, and a clinic ID with a hyphen, which broke the per-clinic marts and took the graded model with it. The AI applied "fail closed" to cases it should have isolated. Bad rows are now quarantined or excluded with a warning, the sharing marts run in a separate model, and every probe is in `run_negative_tests.py`.
- **The post-hook dropped any `clinic_*` schema.** In BigQuery that would let a model build delete datasets it didn't create. It now drops only schemas listed in its own registry.
- **dbt wiring.** The custom `expression_is_true` test didn't accept the `column_name` argument dbt passes, and the post-hook and isolation tests needed `depends_on` hints because their `ref` calls run inside macros. dbt's own errors caught both.

## How I checked the numbers

- `check_output.py` passes.
- `scripts/verify_metrics.py` recounts every metric from the raw CSVs in plain Python, with no dbt or DuckDB, and compares all 536 rows cell by cell. All rows match. It proves the SQL implements the rules as written. It can't prove the rules are the right reading of the brief, because it was written from the same reading. An independent reviewer's recount, written from the README alone, matched `total_bookings` and `avg_lead_time_days` on every row; `cancelled` and `no_shows` differ only by the late-cancellation rule.
- 60 dbt tests run on every build: the data dictionary rules, grain, keys, count consistency, no-show rate bounds, a reconciliation from `fct_bookings` to the mart, freshness, clinic isolation and patient privacy.
- `scripts/run_negative_tests.py` breaks a built warehouse on purpose (a row leaked to another clinic, a dropped row, a mart for an unknown clinic, a `patient_id` column) and checks that the matching test fails each time. It then runs the pipeline on a copy of the data with planted edge cases: an uppercase event type, a booking with no `booked` event, a cancel-then-arrive conflict, a late cancellation, an Adelaide appointment near midnight, and a clinic with no bookings. The build passes, the lifecycle warnings fire, and the recount still matches. Finally, it runs 17 one-row probes, each breaking one rule in a fresh copy of the data (a missing patient, a duplicate `event_id`, an empty or unparseable timestamp, a blank or misspelt timezone, a hyphen or quote in a clinic ID, two IDs that map to one schema name, a lower-case clinic ID, and others). Every run writes the CSV, the recount matches, and the matching warning fires.
- I checked a daylight-saving case by hand: an appointment at 22:45 UTC on 5 April 2026 at an Adelaide clinic is 08:15 on 6 April local time, and the model dates it 6 April.

## What I'd do with another hour

- **Reminder:** confirm the late-cancellation rule with the product team. It moves the network no-show rate by about a percentage point, and they may want the booking app to block cancellations after the start time.
- Add dbt unit tests with small fixed fixtures for each business rule, so a rule change fails a named test.
- Plan for incremental loads. Events arrive up to 35 days late, so an incremental model needs a lookback window of at least that, and recent days' figures will change after publication. Clinics should be told that.
- Schedule `dbt source freshness` and alert on the warning tests' counts, so a sudden rise in redeliveries, late events or missing outcomes pages someone.
- Ask the booking platform team why about 5% of bookings and reschedules arrive late. An incremental pipeline would otherwise receive outcomes before their booking.
- For BigQuery: create the per-clinic datasets and Analytics Hub listings in Terraform, with the dbt macro filling them, and run `dbt build` in CI on every pull request.
- Add a semantic layer on top of the marts so the product team and clinics can ask questions in plain language through AI, and get answers that use the same definitions as these tables. BigQuery has no object called a "semantic view" like Snowflake's. On Google Cloud, Knowledge Catalog ingests semantic models from dbt MetricFlow, Looker LookML and BigQuery Graph measures, and uses them to ground Gemini agents and BigQuery Conversational Analytics ([Google Cloud, October 2026](https://cloud.google.com/blog/products/data-analytics/expanded-semantic-model-support-in-knowledge-catalog)). Since this project is already in dbt, I'd define the metrics in dbt MetricFlow: `total_bookings`, `no_show_rate` with its attended-plus-missed denominator, the late-cancellation rule, and clinic-local dates. The definitions then live in this repository with its tests and code review. They also stay usable if HotDoc changes warehouse or BI tool. For clinics, the semantic model must point at each clinic's own dataset, never the network mart, so an AI answer can't reach another clinic's data.
