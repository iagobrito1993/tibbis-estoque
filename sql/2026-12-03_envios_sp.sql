-- Envios do depósito SP (Full / Agência / Flex) por canal e conta, com comprovante
create table if not exists envios_sp(
  id bigserial primary key,
  data date not null default current_date,
  canal text not null,
  modalidade text not null,
  conta text not null,
  numero text,
  obs text,
  criado_por uuid default auth.uid(),
  criado_em timestamptz not null default now()
);
alter table envios_sp enable row level security;
drop policy if exists envios_ler on envios_sp;
create policy envios_ler on envios_sp for select using (meu_papel() is not null);

alter table encaminhamentos add column if not exists envio_id bigint references envios_sp(id) on delete cascade;
create index if not exists encaminhamentos_envio_idx on encaminhamentos(envio_id);

create table if not exists envio_anexos(
  id bigserial primary key,
  envio_id bigint not null references envios_sp(id) on delete cascade,
  nome text not null,
  caminho text not null,
  tamanho bigint,
  criado_por uuid default auth.uid(),
  criado_em timestamptz not null default now()
);
alter table envio_anexos enable row level security;
drop policy if exists envio_anexos_ler on envio_anexos;
drop policy if exists envio_anexos_inserir on envio_anexos;
drop policy if exists envio_anexos_apagar on envio_anexos;
create policy envio_anexos_ler on envio_anexos for select using (meu_papel() is not null);
create policy envio_anexos_inserir on envio_anexos for insert with check (meu_papel() in ('admin','sp') and criado_por = auth.uid());
create policy envio_anexos_apagar on envio_anexos for delete using (meu_papel() in ('admin','sp'));

insert into storage.buckets(id,name,public) values('comprovantes','comprovantes',false) on conflict (id) do nothing;
drop policy if exists comprovantes_ler on storage.objects;
drop policy if exists comprovantes_inserir on storage.objects;
drop policy if exists comprovantes_apagar on storage.objects;
create policy comprovantes_ler on storage.objects for select using (bucket_id='comprovantes' and meu_papel() is not null);
create policy comprovantes_inserir on storage.objects for insert with check (bucket_id='comprovantes' and meu_papel() in ('admin','sp'));
create policy comprovantes_apagar on storage.objects for delete using (bucket_id='comprovantes' and meu_papel() in ('admin','sp'));

create or replace function registrar_envio(p_canal text, p_modalidade text, p_conta text, p_numero text, p_data date, p_obs text, p_itens jsonb)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare v_id bigint; it jsonb; v_pid bigint; v_q int; v_rest int; v_take int; r record;
        v_tot int := 0; v_dest text; v_lista text := ''; v_nome text;
begin
  perform exigir(array['admin','sp']);
  if coalesce(trim(p_canal),'')='' or coalesce(trim(p_modalidade),'')='' or coalesce(trim(p_conta),'')='' then
    raise exception 'Informe canal, modalidade e conta.'; end if;
  if p_itens is null or jsonb_array_length(p_itens)=0 then raise exception 'Inclua pelo menos um produto.'; end if;
  v_dest := trim(p_modalidade)||' '||trim(p_canal);
  insert into envios_sp(data,canal,modalidade,conta,numero,obs)
    values(coalesce(p_data,current_date),trim(p_canal),trim(p_modalidade),trim(p_conta),nullif(trim(p_numero),''),nullif(trim(p_obs),''))
    returning id into v_id;
  for it in select * from jsonb_array_elements(p_itens) loop
    v_pid := (it->>'produto_id')::bigint; v_q := (it->>'qtd')::int;
    if v_q is null or v_q <= 0 then continue; end if;
    select nome into v_nome from produtos where id = v_pid;
    v_rest := v_q;
    for r in select i.id, coalesce(i.qtd_recebida,0) - coalesce((select sum(e.qtd) from encaminhamentos e where e.item_id = i.id),0) as disp
             from remessa_itens i join remessas rm on rm.id = i.remessa_id
             where i.produto_id = v_pid and rm.status = 'recebida'
             order by rm.data_chegada nulls last, rm.id, i.id
             for update of i loop
      exit when v_rest <= 0;
      continue when r.disp <= 0;
      v_take := least(r.disp, v_rest);
      insert into encaminhamentos(item_id,qtd,destino,conta,envio,data,obs,envio_id)
        values(r.id, v_take, v_dest, trim(p_conta), nullif(trim(p_numero),''), coalesce(p_data,current_date), nullif(trim(p_obs),''), v_id);
      v_rest := v_rest - v_take;
    end loop;
    if v_rest > 0 then raise exception 'Estoque insuficiente em SP para % (faltam % un.).', coalesce(v_nome,'produto'), v_rest; end if;
    v_tot := v_tot + v_q; v_lista := v_lista || format('%s× %s; ', v_q, v_nome);
  end loop;
  if v_tot = 0 then raise exception 'Informe a quantidade de pelo menos um produto.'; end if;
  begin
    perform notificar('Envio do depósito SP',
      format('Envio #%s · %s (%s)%s · %s un.: %s', v_id, v_dest, trim(p_conta),
        coalesce(' · nº '||nullif(trim(p_numero),''),''), v_tot, left(v_lista,600)));
  exception when others then null;
  end;
  return v_id;
end $$;

create or replace function desfazer_envio(p_id bigint)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  perform exigir(array['admin','sp']);
  delete from envios_sp where id = p_id;
end $$;

grant execute on function registrar_envio(text,text,text,text,date,text,jsonb) to authenticated;
grant execute on function desfazer_envio(bigint) to authenticated;
select 'ok' as resultado;
