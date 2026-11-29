with months as (
    select ymd_date, {{ next_month('ymd_date') }} as next_month_date
    from {{ ref('dim_date') }}
), observations as (
    select * from {{ ref('int_fuel_observations') }}
)
select
    m.ymd_date,
    max(case when o.ymd_date <= m.ymd_date then 1 else 0 end) as has_start,
    max(case when o.ymd_date >= m.next_month_date then 1 else 0 end) as has_end,
    max(case
        when o.previous_date < m.next_month_date
          and o.ymd_date > m.ymd_date
          and date_diff('day', o.previous_date, o.ymd_date) > 7
        then 1 else 0 end) as has_gap
from months m
left join observations o on true
group by m.ymd_date
