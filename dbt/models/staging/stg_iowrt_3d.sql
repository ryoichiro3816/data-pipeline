select
    cast(date as date) as ymd_date,
    series,
    group_code,
    cast(sales as double) as sales,
    cast(volume as double) as volume
from {{ source('raw', 'iowrt_3d') }}
where snapshot_id = {{ snapshot_id('iowrt_3d') }}
