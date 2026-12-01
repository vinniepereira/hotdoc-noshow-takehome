-- Every clinic's timezone must be a real IANA name. An invalid one would
-- stop us placing that clinic's appointments on its calendar.
select clinic_id, timezone
from {{ ref('stg_clinics') }}
where timezone not in (select name from pg_timezone_names())
