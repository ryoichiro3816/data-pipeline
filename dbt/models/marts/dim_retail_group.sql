select group_code, group_name from {{ ref('stg_msic') }}
union all
select 'ALL' as group_code, 'Wholesale and retail trade: headline total' as group_name
