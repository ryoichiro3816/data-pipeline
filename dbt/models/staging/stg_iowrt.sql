select
    cast(date as date) as ymd_date,
    series,
    cast(sales as double) as sales,
    cast(volume as double) as volume,
    cast(volume_sa as double) as volume_sa
from {{ source('raw', 'iowrt') }}
where snapshot_id = {{ snapshot_id('iowrt') }}
