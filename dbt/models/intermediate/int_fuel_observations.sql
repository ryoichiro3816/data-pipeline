select
    ymd_date,
    ron95,
    ron97,
    diesel,
    lag(ymd_date) over (order by ymd_date) as previous_date
from {{ ref('stg_fuelprice') }}
where series_type = 'level'
  and ymd_date <= {{ logical_run_date() }}
