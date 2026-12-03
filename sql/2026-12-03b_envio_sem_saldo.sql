-- Envio do depósito SP: permite lançar item sem saldo registrado no sistema (fica marcado "sem saldo")
alter table encaminhamentos alter column item_id drop not null;
alter table encaminhamentos add column if not exists produto_id bigint references produtos(id);

create or replace function registrar_envio(p_canal text, p_modalidade text, p_conta text, p_numero text, p_data date, p_obs text, p_itens jsonb)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare v_id bigint; it jsonb; v_pid bigint; v_q int; v_rest int; v_take int; r record;
        v_tot int := 0; v_dest text; v_lista text := ''; v_nome text; v_sem int := 0;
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
    if v_nome is null then raise exception 'Produto não encontrado.'; end if;
    v_rest := v_q;
    for r in select i.id, coalesce(i.qtd_recebida,0) - coalesce((select sum(e.qtd) from encaminhamentos e where e.item_id = i.id),0) as disp
             from remessa_itens i join remessas rm on rm.id = i.remessa_id
             where i.produto_id = v_pid and rm.status = 'recebida'
             order by rm.data_chegada nulls last, rm.id, i.id
             for update of i loop
      exit when v_rest <= 0;
      continue when r.disp <= 0;
      v_take := least(r.disp, v_rest);
      insert into encaminhamentos(item_id,produto_id,qtd,destino,conta,envio,data,obs,envio_id)
        values(r.id, v_pid, v_take, v_dest, trim(p_conta), nullif(trim(p_numero),''), coalesce(p_data,current_date), nullif(trim(p_obs),''), v_id);
      v_rest := v_rest - v_take;
    end loop;
    if v_rest > 0 then
      insert into encaminhamentos(item_id,produto_id,qtd,destino,conta,envio,data,obs,envio_id)
        values(null, v_pid, v_rest, v_dest, trim(p_conta), nullif(trim(p_numero),''), coalesce(p_data,current_date), 'sem saldo no sistema', v_id);
      v_sem := v_sem + v_rest;
    end if;
    v_tot := v_tot + v_q; v_lista := v_lista || format('%s× %s; ', v_q, v_nome);
  end loop;
  if v_tot = 0 then raise exception 'Informe a quantidade de pelo menos um produto.'; end if;
  begin
    perform notificar('Envio do depósito SP',
      format('Envio #%s · %s (%s)%s · %s un.%s: %s', v_id, v_dest, trim(p_conta),
        coalesce(' · nº '||nullif(trim(p_numero),''),''), v_tot,
        case when v_sem>0 then format(' (%s sem saldo no sistema)', v_sem) else '' end, left(v_lista,600)));
  exception when others then null;
  end;
  return v_id;
end $$;
select 'ok' as resultado;
