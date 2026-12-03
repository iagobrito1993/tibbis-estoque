-- Transportadora / tipo de frete da remessa Cuiabá → SP
alter table remessas add column if not exists transportadora text not null default 'Carvalima - Terrestre';
create or replace function definir_transportadora(p_remessa bigint, p_transportadora text)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  perform exigir(array['admin','cuiaba','sp']);
  if coalesce(trim(p_transportadora),'')='' then raise exception 'Informe a transportadora.'; end if;
  update remessas set transportadora = trim(p_transportadora) where id = p_remessa;
end $$;
grant execute on function definir_transportadora(bigint,text) to authenticated;
select 'ok' as resultado;
