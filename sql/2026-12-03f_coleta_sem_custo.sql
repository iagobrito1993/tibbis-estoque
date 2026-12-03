-- Coleta aérea: perfil "coleta" não vê nem lança custo; observação e fotos da coleta
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid='frete_anexos'::regclass and contype='c' and pg_get_constraintdef(oid) like '%tipo%' loop
    execute format('alter table frete_anexos drop constraint %I', c); end loop;
end $$;
alter table frete_anexos add constraint frete_anexos_tipo_check check (tipo in ('cte','pagamento','coleta','coleta_foto'));

-- perfil coleta: só as fotos da coleta (não vê o comprovante de custo)
drop policy if exists frete_anexos_coleta_ler on frete_anexos;
drop policy if exists frete_anexos_coleta_inserir on frete_anexos;
drop policy if exists frete_anexos_coleta_apagar on frete_anexos;
create policy frete_anexos_coleta_ler on frete_anexos for select using (meu_papel()='coleta' and tipo='coleta_foto');
create policy frete_anexos_coleta_inserir on frete_anexos for insert with check (meu_papel()='coleta' and tipo='coleta_foto' and criado_por=auth.uid());
create policy frete_anexos_coleta_apagar on frete_anexos for delete using (meu_papel()='coleta' and tipo='coleta_foto' and criado_por=auth.uid());
drop policy if exists fretes_coleta_ler on storage.objects;
drop policy if exists fretes_coleta_inserir on storage.objects;
drop policy if exists fretes_coleta_apagar on storage.objects;
create policy fretes_coleta_ler on storage.objects for select using (bucket_id='fretes' and meu_papel()='coleta' and name like '%/coleta\_foto-%');
create policy fretes_coleta_inserir on storage.objects for insert with check (bucket_id='fretes' and meu_papel()='coleta' and name like '%/coleta\_foto-%');
create policy fretes_coleta_apagar on storage.objects for delete using (bucket_id='fretes' and meu_papel()='coleta' and name like '%/coleta\_foto-%');

-- custo da coleta: só administrador e Cuiabá
create or replace function definir_coleta_valor(p_remessa bigint, p_valor numeric)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  perform exigir(array['admin','cuiaba']);
  if p_valor is null or p_valor < 0 then raise exception 'Valor da coleta inválido.'; end if;
  if (select status from remessas where id = p_remessa) = 'cancelada' then raise exception 'Remessa cancelada.'; end if;
  update remessas set coleta_valor = p_valor where id = p_remessa;
  perform recalcular_custo_remessa(p_remessa);
end $$;

-- observação da coleta (pode salvar a qualquer momento)
create or replace function salvar_obs_coleta(p_remessa bigint, p_obs text)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  perform exigir(array['admin','coleta']);
  if (select status from remessas where id = p_remessa) = 'cancelada' then raise exception 'Remessa cancelada.'; end if;
  update remessas set coleta_obs = nullif(trim(p_obs),'') where id = p_remessa;
end $$;
grant execute on function salvar_obs_coleta(bigint,text) to authenticated;
select 'ok' as resultado;
