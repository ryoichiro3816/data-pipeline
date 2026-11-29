select * from {{ ref('fct_retail_trade_monthly') }}
where ymd_date <> cast(date_trunc('month', ymd_date) as date)
