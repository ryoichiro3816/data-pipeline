select
    cast(date as date) as ymd_date,
    series_type,
    cast(ron95 as double) as ron95,
    cast(ron97 as double) as ron97,
    cast(diesel as double) as diesel
from {{ source('raw', 'fuelprice') }}
where snapshot_id = {{ snapshot_id('fuelprice') }}
