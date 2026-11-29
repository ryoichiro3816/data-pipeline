select ymd_date, group_code, count(*) as row_count
from {{ ref('mart_retail_fuel_monthly') }}
group by ymd_date, group_code
having count(*) > 1
