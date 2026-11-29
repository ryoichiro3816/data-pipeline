select ymd_date, count(*) as row_count
from {{ ref('int_fuel_observations') }}
group by ymd_date
having count(*) > 1
