-- publicar: auto
-- Rodrigo 31/12 (Diovani): criança sem CPF vai na lista como "Criança, 6 anos"; o rótulo do banco não pode virar "Passaporte CRIANÇA6ANOS"
create or replace function public.doc_rotulado(d text)
 returns text language sql immutable as $function$
  select case
    when coalesce(btrim(d), '') = '' then coalesce(d, '')
    when d ~* '^crian' then btrim(d)
    when d ~ '^\d{3}\.\d{3}\.\d{3}-\d{2}$' then d
    else (
      with n as (
        select upper(regexp_replace(regexp_replace(btrim(d), '^(DNI|PAS+APORTE|PASSPORT)[\s:]*', '', 'i'), '[\s.\-]', '', 'g')) as v
      )
      select case when v ~ '^\d+$' then 'DNI ' || v else 'Passaporte ' || v end from n
    )
  end
$function$;
