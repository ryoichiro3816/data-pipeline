select group_code, desc_en as group_name
from {{ source('raw', 'msic') }}
where snapshot_id = {{ snapshot_id('msic') }}
