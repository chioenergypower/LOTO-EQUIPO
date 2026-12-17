-- 171b · Chio 17/12: el pellet también lo lleva Limpieza (sale en «👕 Falta por llevar» en días de solo activación).
create or replace function privado._es_extra(t text) returns boolean language sql immutable as $$
  select coalesce(t, '') ~* '(edred|almohad|\mcuna|trona|cama extra|supletori|sof[aá] ?cama|manta|n[oó]rdico|papel|toalla|s[aá]bana|funda|coj[ií]n|barrera|exprimidor|cafetera|hervidor|tostadora|secador|plancha|calefactor|vaso|copa|olla|sart[eé]n|pellet)'
     and coalesce(t, '') !~* '(entrada anticipada|entrada temprana|salida tard)'
$$;
