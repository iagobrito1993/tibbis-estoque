-- Documentos do frete de cada remessa: CT-e (conhecimento) e comprovante de pagamento
create table if not exists frete_anexos(
  id bigserial primary key,
  remessa_id bigint not null references remessas(id) on delete cascade,
  tipo text not null check (tipo in ('cte','pagamento')),
  nome text not null,
  caminho text not null,
  tamanho bigint,
  criado_por uuid default auth.uid(),
  criado_em timestamptz not null default now()
);
alter table frete_anexos enable row level security;
drop policy if exists frete_anexos_ler on frete_anexos;
drop policy if exists frete_anexos_inserir on frete_anexos;
drop policy if exists frete_anexos_apagar on frete_anexos;
create policy frete_anexos_ler on frete_anexos for select using (meu_papel() in ('admin','cuiaba','socio'));
create policy frete_anexos_inserir on frete_anexos for insert with check (meu_papel() in ('admin','cuiaba') and criado_por = auth.uid());
create policy frete_anexos_apagar on frete_anexos for delete using (meu_papel() in ('admin','cuiaba'));
insert into storage.buckets(id,name,public) values('fretes','fretes',false) on conflict (id) do nothing;
drop policy if exists fretes_ler on storage.objects;
drop policy if exists fretes_inserir on storage.objects;
drop policy if exists fretes_apagar on storage.objects;
create policy fretes_ler on storage.objects for select using (bucket_id='fretes' and meu_papel() in ('admin','cuiaba','socio'));
create policy fretes_inserir on storage.objects for insert with check (bucket_id='fretes' and meu_papel() in ('admin','cuiaba'));
create policy fretes_apagar on storage.objects for delete using (bucket_id='fretes' and meu_papel() in ('admin','cuiaba'));
select 'ok' as resultado;
