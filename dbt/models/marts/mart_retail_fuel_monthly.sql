select
    r.ymd_date,
    r.group_code,
    g.group_name,
    r.sales,
    r.volume,
    r.volume_sa,
    f.ron95,
    f.ron97,
    f.diesel,
    f.observation_count as fuel_observation_count
from {{ ref('fct_retail_trade_monthly') }} r
left join {{ ref('dim_retail_group') }} g on r.group_code = g.group_code
left join {{ ref('fct_fuel_price_monthly') }} f on r.ymd_date = f.ymd_date
