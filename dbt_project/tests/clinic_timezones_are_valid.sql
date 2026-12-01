-- Every clinic's timezone should be a real IANA name. Staging sets an invalid
-- or missing one to null, which leaves that clinic's bookings out of the
-- marts. This warns so the reference data gets fixed.
{{ config(severity='warn') }}
select clinic_id, timezone_raw
from {{ ref('stg_clinics') }}
where timezone is null
