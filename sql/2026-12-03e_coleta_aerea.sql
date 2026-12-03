-- Coleta aérea (Gollog): caixas-mãe bipadas, custo da coleta com anexo, perfil "coleta"
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid='perfis'::regclass and contype='c' and pg_get_constraintdef(oid) like '%papel%' loop
    execute format('alter table perfis drop constraint %I', c); end loop;
  for c in select conname from pg_constraint where conrelid='frete_anexos'::regclass and contype='c' and pg_get_constraintdef(oid) like '%tipo%' loop
    execute format('alter table frete_anexos drop constraint %I', c); end loop;
end $$;
alter table perfis add constraint perfis_papel_check check (papel in ('admin','cuiaba','sp','socio','coleta'));
alter table frete_anexos add constraint frete_anexos_tipo_check check (tipo in ('cte','pagamento','coleta'));

alter table remessas add column if not exists coleta_valor numeric;
alter table remessas add column if not exists coleta_data date;
alter table remessas add column if not exists coleta_obs text;
alter table remessas add column if not exists coleta_por uuid;

create table if not exists coleta_caixas(
  id bigserial primary key,
  remessa_id bigint not null references remessas(id) on delete cascade,
  codigo text not null,
  criado_por uuid default auth.uid(),
  criado_em timestamptz not null default now(),
  unique(remessa_id, codigo)
);
alter table coleta_caixas enable row level security;
drop policy if exists coleta_caixas_ler on coleta_caixas;
create policy coleta_caixas_ler on coleta_caixas for select using (meu_papel() is not null);

drop policy if exists frete_anexos_coleta_ler on frete_anexos;
drop policy if exists frete_anexos_coleta_inserir on frete_anexos;
drop policy if exists frete_anexos_coleta_apagar on frete_anexos;
create policy frete_anexos_coleta_ler on frete_anexos for select using (meu_papel()='coleta' and tipo='coleta');
create policy frete_anexos_coleta_inserir on frete_anexos for insert with check (meu_papel()='coleta' and tipo='coleta' and criado_por=auth.uid());
create policy frete_anexos_coleta_apagar on frete_anexos for delete using (meu_papel()='coleta' and tipo='coleta');
drop policy if exists fretes_coleta_ler on storage.objects;
drop policy if exists fretes_coleta_inserir on storage.objects;
drop policy if exists fretes_coleta_apagar on storage.objects;
create policy fretes_coleta_ler on storage.objects for select using (bucket_id='fretes' and meu_papel()='coleta' and name like '%/coleta-%');
create policy fretes_coleta_inserir on storage.objects for insert with check (bucket_id='fretes' and meu_papel()='coleta' and name like '%/coleta-%');
create policy fretes_coleta_apagar on storage.objects for delete using (bucket_id='fretes' and meu_papel()='coleta' and name like '%/coleta-%');

-- recalcula o custo por unidade em SP: (frete + coleta) ÷ unidades da remessa
create or replace function recalcular_custo_remessa(p_remessa bigint)
returns void language plpgsql security definer set search_path to 'public' as $$
declare v_total int; v_fr numeric; v_col numeric; v_fu numeric;
begin
  select sum(qtd_enviada) into v_total from remessa_itens where remessa_id = p_remessa;
  if coalesce(v_total,0) = 0 then return; end if;
  select coalesce(frete,0) into v_fr from remessas_custo where remessa_id = p_remessa;
  select coalesce(coleta_valor,0) into v_col from remessas where id = p_remessa;
  v_fu := round((coalesce(v_fr,0) + coalesce(v_col,0)) / v_total, 4);
  update remessas_custo set frete_unit = v_fu where remessa_id = p_remessa;
  if not found then insert into remessas_custo(remessa_id,frete,frete_unit) values(p_remessa,0,v_fu); end if;
  update remessa_itens_custo ic set frete_unit = v_fu, custo_sp = ic.custo_medio_saida + v_fu
    from remessa_itens i where i.id = ic.item_id and i.remessa_id = p_remessa;
end $$;
revoke execute on function recalcular_custo_remessa(bigint) from public, anon, authenticated;

create or replace function definir_frete(p_remessa bigint, p_frete numeric)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  perform exigir(array['admin','cuiaba']);
  if p_frete is null or p_frete < 0 then raise exception 'Frete inválido.'; end if;
  if (select status from remessas where id = p_remessa) = 'cancelada' then raise exception 'Remessa cancelada.'; end if;
  if not exists (select 1 from remessa_itens where remessa_id = p_remessa) then raise exception 'Remessa sem itens.'; end if;
  update remessas_custo set frete = p_frete where remessa_id = p_remessa;
  if not found then insert into remessas_custo(remessa_id,frete,frete_unit) values(p_remessa,p_frete,0); end if;
  perform recalcular_custo_remessa(p_remessa);
end $$;

create or replace function definir_coleta_valor(p_remessa bigint, p_valor numeric)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  perform exigir(array['admin','cuiaba','coleta']);
  if p_valor is null or p_valor < 0 then raise exception 'Valor da coleta inválido.'; end if;
  if (select status from remessas where id = p_remessa) = 'cancelada' then raise exception 'Remessa cancelada.'; end if;
  update remessas set coleta_valor = p_valor where id = p_remessa;
  perform recalcular_custo_remessa(p_remessa);
end $$;

create or replace function bipar_caixa(p_remessa bigint, p_codigo text)
returns int language plpgsql security definer set search_path to 'public' as $$
declare v_n int;
begin
  perform exigir(array['admin','coleta']);
  if coalesce(trim(p_codigo),'') = '' then raise exception 'Código vazio.'; end if;
  if (select status from remessas where id = p_remessa) is distinct from 'em_rota' then raise exception 'Esta remessa não está em rota.'; end if;
  insert into coleta_caixas(remessa_id,codigo) values(p_remessa, trim(p_codigo)) on conflict (remessa_id,codigo) do nothing;
  if not found then raise exception 'Esta caixa já foi bipada.'; end if;
  select count(*) into v_n from coleta_caixas where remessa_id = p_remessa;
  return v_n;
end $$;

create or replace function remover_caixa(p_id bigint)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  perform exigir(array['admin','coleta']);
  delete from coleta_caixas where id = p_id;
end $$;

create or replace function concluir_coleta(p_remessa bigint, p_data date, p_obs text)
returns void language plpgsql security definer set search_path to 'public' as $$
declare v_n int; v_vol int;
begin
  perform exigir(array['admin','coleta']);
  select count(*) into v_n from coleta_caixas where remessa_id = p_remessa;
  if v_n = 0 then raise exception 'Bipe pelo menos uma caixa antes de concluir.'; end if;
  update remessas set coleta_data = coalesce(p_data,current_date), coleta_por = auth.uid(), coleta_obs = nullif(trim(p_obs),'') where id = p_remessa returning volumes into v_vol;
  begin
    perform notificar('Coleta aérea concluída', format('Remessa #%s · %s caixa(s) coletada(s)%s%s', p_remessa, v_n,
      case when v_vol is not null then format(' de %s', v_vol) else '' end, coalesce(' · '||nullif(trim(p_obs),''),'')));
  exception when others then null; end;
end $$;

create or replace function reabrir_coleta(p_remessa bigint)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  perform exigir(array['admin','coleta']);
  update remessas set coleta_data = null, coleta_por = null where id = p_remessa and status = 'em_rota';
end $$;

create or replace function definir_papel(p_user uuid, p_papel text)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  perform exigir(array['admin']);
  if p_user = auth.uid() and coalesce(p_papel,'') <> 'admin' then raise exception 'Você não pode tirar seu próprio acesso de administrador.'; end if;
  if p_papel is not null and p_papel not in ('admin','cuiaba','sp','socio','coleta') then raise exception 'Papel inválido.'; end if;
  update perfis set papel = p_papel where user_id = p_user;
end $$;

grant execute on function definir_coleta_valor(bigint,numeric), bipar_caixa(bigint,text), remover_caixa(bigint), concluir_coleta(bigint,date,text), reabrir_coleta(bigint) to authenticated;
select 'ok' as resultado;
