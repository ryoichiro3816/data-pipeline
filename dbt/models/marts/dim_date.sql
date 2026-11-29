select distinct
    ymd_date,
    extract(year from ymd_date) as year_number,
    extract(month from ymd_date) as month_number
from {{ ref('fct_retail_trade_monthly') }}
