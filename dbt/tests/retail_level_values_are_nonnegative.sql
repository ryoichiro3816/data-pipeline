select * from {{ ref('fct_retail_trade_monthly') }}
where sales < 0 or volume < 0 or volume_sa < 0
