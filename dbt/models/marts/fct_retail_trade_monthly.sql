select ymd_date, 'ALL' as group_code, sales, volume, volume_sa
from {{ ref('stg_iowrt') }}
where series = 'abs'
  and ymd_date >= {{ analysis_start() }}
  and ymd_date < cast(date_trunc('month', {{ logical_run_date() }}) as date)
union all
select ymd_date, group_code, sales, volume, cast(null as double) as volume_sa
from {{ ref('stg_iowrt_3d') }}
where series = 'abs'
  and ymd_date >= {{ analysis_start() }}
  and ymd_date < cast(date_trunc('month', {{ logical_run_date() }}) as date)
