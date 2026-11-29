select
    cast(date_trunc('month', ymd_date) as date) as ymd_date,
    avg(ron95) as ron95,
    avg(ron97) as ron97,
    avg(diesel) as diesel,
    count(*) as observation_count
from {{ ref('int_fuel_observations') }}
where ymd_date >= {{ analysis_start() }}
  and ymd_date < cast(date_trunc('month', {{ logical_run_date() }}) as date)
group by 1
