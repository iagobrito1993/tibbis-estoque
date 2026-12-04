-- =====================================================================
-- Tibiis Estoque — Etiquetas das plataformas por produto/conta/SKU na REMESSA (Cuiabá → SP)
-- Somente ACRÉSCIMOS: nenhuma tabela, função ou política existente é alterada.
-- Arquivos no bucket "etiquetas" já existente, pasta  rem<id>/  (políticas atuais: admin, cuiaba, sp).
-- =====================================================================
begin;

create table if not exists public.remessa_etiquetas (
  id             bigserial primary key,
  remessa_id     bigint not null references public.remessas(id) on delete cascade,
  produto_id     bigint not null references public.produtos(id),
  plataforma     text not null,
  conta          text not null,
  sku            text not null,
  qtd            integer not null check (qtd > 0),
  nome           text,          -- nome original do PDF
  caminho        text,          -- caminho no bucket "etiquetas" (null = PDF pendente)
  tamanho        bigint,
  criado_por     uuid default auth.uid(),
  criado_em      timestamptz not null default now(),
  atualizado_por uuid,
  atualizado_em  timestamptz,
  unique (remessa_id, produto_id, plataforma, conta, sku)
);
create index if not exists remessa_etiquetas_rem_idx on public.remessa_etiquetas(remessa_id);

drop trigger if exists trg_rem_etiquetas_atualizado on public.remessa_etiquetas;
create trigger trg_rem_etiquetas_atualizado before update on public.remessa_etiquetas
  for each row execute function public.tocar_atualizado();

alter table public.remessa_etiquetas enable row level security;

create policy rem_etq_ler on public.remessa_etiquetas for select
  using (meu_papel() is not null);
create policy rem_etq_gravar on public.remessa_etiquetas for all
  using (pode_foto() and exists (select 1 from public.remessas r where r.id = remessa_id and r.status <> 'cancelada'))
  with check (pode_foto() and exists (select 1 from public.remessas r where r.id = remessa_id and r.status <> 'cancelada'));

commit;

-- DESFAZER (se precisar):
-- drop table if exists public.remessa_etiquetas;
