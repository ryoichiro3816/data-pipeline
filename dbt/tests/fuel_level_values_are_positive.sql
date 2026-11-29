select * from {{ ref('int_fuel_observations') }}
where ron95 <= 0 or ron97 <= 0 or diesel <= 0
   or ron95 is null or ron97 is null or diesel is null
