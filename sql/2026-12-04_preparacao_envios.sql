-- =====================================================================
-- Tibiis Estoque — Preparação de envios com etiquetas por produto/SKU
-- Somente ACRÉSCIMOS: nenhuma tabela, função ou política existente é alterada.
-- O estoque SP continua sendo baixado pela função existente registrar_envio,
-- chamada apenas na finalização.
-- =====================================================================
begin;

-- 1) Cabeçalho da preparação (rascunho do envio)
create table if not exists public.envio_preparos (
  id             bigserial primary key,
  canal          text not null,
  modalidade     text not null,
  conta          text not null,
  numero         text,
  data           date not null default current_date,
  obs            text,
  status         text not null default 'preparando'
                 check (status in ('preparando','finalizado','cancelado')),
  envio_id       bigint references public.envios_sp(id) on delete set null,
  criado_por     uuid default auth.uid(),
  criado_em      timestamptz not null default now(),
  atualizado_por uuid,
  atualizado_em  timestamptz,
  finalizado_por uuid,
  finalizado_em  timestamptz
);

-- 2) Produtos da preparação (um por produto — evita duplicidade)
create table if not exists public.envio_preparo_itens (
  id          bigserial primary key,
  preparo_id  bigint not null references public.envio_preparos(id) on delete cascade,
  produto_id  bigint not null references public.produtos(id),
  qtd         integer not null check (qtd > 0),
  criado_por  uuid default auth.uid(),
  criado_em   timestamptz not null default now(),
  atualizado_por uuid,
  atualizado_em  timestamptz,
  unique (preparo_id, produto_id)
);

-- 3) Etiquetas: plataforma + SKU + quantidade + PDF, por produto
create table if not exists public.envio_etiquetas (
  id          bigserial primary key,
  preparo_id  bigint not null references public.envio_preparos(id) on delete cascade,
  item_id     bigint not null references public.envio_preparo_itens(id) on delete cascade,
  produto_id  bigint not null references public.produtos(id),
  envio_id    bigint references public.envios_sp(id) on delete set null,
  plataforma  text not null,
  sku         text not null,
  qtd         integer not null check (qtd > 0),
  nome        text,          -- nome original do PDF
  caminho     text,          -- caminho no bucket "etiquetas" (null = etiqueta pendente)
  tamanho     bigint,
  criado_por  uuid default auth.uid(),
  criado_em   timestamptz not null default now(),
  atualizado_por uuid,
  atualizado_em  timestamptz,
  unique (item_id, plataforma, sku)
);

create index if not exists envio_preparos_status_idx   on public.envio_preparos(status);
create index if not exists envio_preparo_itens_prep_idx on public.envio_preparo_itens(preparo_id);
create index if not exists envio_etiquetas_prep_idx     on public.envio_etiquetas(preparo_id);
create index if not exists envio_etiquetas_item_idx     on public.envio_etiquetas(item_id);
create index if not exists envio_etiquetas_envio_idx    on public.envio_etiquetas(envio_id);

-- 4) Registro de quem alterou e quando
create or replace function public.tocar_atualizado()
returns trigger language plpgsql set search_path to 'public' as $$
begin
  new.atualizado_por := auth.uid();
  new.atualizado_em  := now();
  return new;
end $$;

drop trigger if exists trg_preparos_atualizado on public.envio_preparos;
create trigger trg_preparos_atualizado before update on public.envio_preparos
  for each row execute function public.tocar_atualizado();
drop trigger if exists trg_preparo_itens_atualizado on public.envio_preparo_itens;
create trigger trg_preparo_itens_atualizado before update on public.envio_preparo_itens
  for each row execute function public.tocar_atualizado();
drop trigger if exists trg_etiquetas_atualizado on public.envio_etiquetas;
create trigger trg_etiquetas_atualizado before update on public.envio_etiquetas
  for each row execute function public.tocar_atualizado();

-- 5) Permissões (mesmo padrão dos comprovantes de envio: lê quem tem papel; lança admin/sp)
alter table public.envio_preparos      enable row level security;
alter table public.envio_preparo_itens enable row level security;
alter table public.envio_etiquetas     enable row level security;

create policy preparos_ler on public.envio_preparos for select
  using (meu_papel() is not null);
create policy preparos_inserir on public.envio_preparos for insert
  with check (meu_papel() = any (array['admin','sp']) and criado_por = auth.uid() and status = 'preparando');
create policy preparos_editar on public.envio_preparos for update
  using (meu_papel() = any (array['admin','sp']) and status = 'preparando')
  with check (meu_papel() = any (array['admin','sp']) and status in ('preparando','cancelado'));

create policy preparo_itens_ler on public.envio_preparo_itens for select
  using (meu_papel() is not null);
create policy preparo_itens_gravar on public.envio_preparo_itens for all
  using (meu_papel() = any (array['admin','sp'])
         and exists (select 1 from public.envio_preparos p where p.id = preparo_id and p.status = 'preparando'))
  with check (meu_papel() = any (array['admin','sp'])
         and exists (select 1 from public.envio_preparos p where p.id = preparo_id and p.status = 'preparando'));

create policy etiquetas_env_ler on public.envio_etiquetas for select
  using (meu_papel() is not null);
create policy etiquetas_env_inserir on public.envio_etiquetas for insert
  with check (meu_papel() = any (array['admin','sp'])
         and exists (select 1 from public.envio_preparos p where p.id = preparo_id and p.status = 'preparando'));
create policy etiquetas_env_apagar on public.envio_etiquetas for delete
  using (meu_papel() = any (array['admin','sp'])
         and exists (select 1 from public.envio_preparos p where p.id = preparo_id and p.status = 'preparando'));
-- Substituir o PDF continua permitido depois de finalizado (admin/sp)
create policy etiquetas_env_editar on public.envio_etiquetas for update
  using (meu_papel() = any (array['admin','sp']))
  with check (meu_papel() = any (array['admin','sp']));

-- 6) Finalização: bloqueia se faltar etiqueta e baixa o estoque pela função existente
create or replace function public.finalizar_preparo(p_id bigint)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare
  v      public.envio_preparos;
  v_pend integer;
  v_itens jsonb;
  v_env  bigint;
begin
  perform exigir(array['admin','sp']);
  select * into v from envio_preparos where id = p_id for update;
  if not found then raise exception 'Preparação % não encontrada.', p_id; end if;
  if v.status <> 'preparando' then raise exception 'Esta preparação já está %.', v.status; end if;
  if not exists (select 1 from envio_preparo_itens where preparo_id = p_id) then
    raise exception 'Adicione pelo menos um produto.';
  end if;

  select count(*) into v_pend
    from envio_preparo_itens i
   where i.preparo_id = p_id
     and ( not exists (select 1 from envio_etiquetas e where e.item_id = i.id)
        or exists (select 1 from envio_etiquetas e where e.item_id = i.id and e.caminho is null)
        or coalesce((select sum(e.qtd) from envio_etiquetas e where e.item_id = i.id), 0) <> i.qtd );
  if v_pend > 0 then
    raise exception '% produto(s) com etiqueta pendente ou com soma dos SKUs diferente da quantidade.', v_pend;
  end if;

  select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'qtd', qtd) order by id)
    into v_itens from envio_preparo_itens where preparo_id = p_id;

  v_env := registrar_envio(v.canal, v.modalidade, v.conta, v.numero, v.data, v.obs, v_itens);

  update envio_preparos
     set status = 'finalizado', envio_id = v_env, finalizado_por = auth.uid(), finalizado_em = now()
   where id = p_id;
  update envio_etiquetas set envio_id = v_env where preparo_id = p_id;
  return v_env;
end $$;

revoke all on function public.finalizar_preparo(bigint) from public, anon;
grant execute on function public.finalizar_preparo(bigint) to authenticated;

-- 7) Arquivos: usa o bucket "etiquetas" já existente (privado, PDF/PNG/JPG, até 20 MB).
--    As políticas atuais do bucket já permitem ler (qualquer papel) e anexar/remover (admin, cuiaba, sp).
--    Os PDFs ficam na pasta  prep<id>/  — separados das etiquetas das remessas.
--    Nenhuma alteração no storage é necessária.

commit;

-- =====================================================================
-- DESFAZER (só se precisar voltar atrás — não apaga nada das tabelas antigas):
-- drop function if exists public.finalizar_preparo(bigint);
-- drop table if exists public.envio_etiquetas;
-- drop table if exists public.envio_preparo_itens;
-- drop table if exists public.envio_preparos;
-- drop function if exists public.tocar_atualizado();
-- =====================================================================
