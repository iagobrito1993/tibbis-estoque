create or replace function definir_volumes(p_remessa bigint, p_volumes int)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  perform exigir(array['admin','cuiaba','sp']);
  if p_volumes is null or p_volumes <= 0 then raise exception 'Quantidade de caixas inválida.'; end if;
  update remessas set volumes = p_volumes where id = p_remessa and status = 'em_rota';
  if not found then raise exception 'Só dá para alterar remessas em rota.'; end if;
end $$;
grant execute on function definir_volumes(bigint,int) to authenticated;
select 'ok' as resultado;
