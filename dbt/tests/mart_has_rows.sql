select count(*) as row_count
from {{ ref('mart_retail_fuel_monthly') }}
having count(*) = 0
