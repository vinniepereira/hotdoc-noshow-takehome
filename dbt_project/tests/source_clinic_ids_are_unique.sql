-- clinics.csv should list each clinic once. Staging keeps one row per clinic,
-- so this checks the raw file, where a duplicate can still appear.
{{ config(severity='warn') }}
select upper(trim(clinic_id)) as clinic_id, count(*) as rows_in_file
from {{ source('raw', 'clinics') }}
group by 1
having count(*) > 1
