select *
from {{ ref('int_fuel_month_coverage') }}
where has_start <> 1 or has_end <> 1 or has_gap <> 0
