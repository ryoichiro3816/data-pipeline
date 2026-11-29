select 'iowrt' as dataset, count(*) as row_count
from {{ ref('stg_iowrt') }}
where series = 'abs'
  and ymd_date >= {{ analysis_start() }}
  and ymd_date < cast(date_trunc('month', {{ logical_run_date() }}) as date)
having count(*) = 0
union all
select 'iowrt_3d' as dataset, count(*) as row_count
from {{ ref('stg_iowrt_3d') }}
where series = 'abs'
  and ymd_date >= {{ analysis_start() }}
  and ymd_date < cast(date_trunc('month', {{ logical_run_date() }}) as date)
having count(*) = 0
