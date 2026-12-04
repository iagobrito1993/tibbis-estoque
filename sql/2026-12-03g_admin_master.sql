-- Administrador master (Iago): vê tudo, inclusive os acessos de cada usuário.
-- Administrador comum: faz tudo, mas não vê os acessos (registro/último acesso) nem altera o master.
alter table perfis add column if not exists master boolean not null default false;
update perfis set master = true where user_id = '9adf2bb8-d982-483a-af6f-dd85e048a59e';

create or replace function eu_master()
returns boolean language sql stable security definer set search_path to 'public' as $$
  select coalesce((select master from perfis where user_id = auth.uid() and papel = 'admin'), false);
$$;
grant execute on function eu_master() to authenticated;

-- registro de acessos: leitura só para o master
do $$ declare p text; begin
  for p in select policyname from pg_policies where schemaname='public' and tablename='acessos' and cmd in ('SELECT','ALL') loop
    execute format('drop policy %I on acessos', p); end loop;
end $$;
create policy acessos_ler_master on acessos for select using (eu_master());

-- ninguém se torna master pela tela; admin comum não mexe no acesso do master
create or replace function definir_papel(p_user uuid, p_papel text)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  perform exigir(array['admin']);
  if p_user = auth.uid() and coalesce(p_papel,'') <> 'admin' then raise exception 'Você não pode tirar seu próprio acesso de administrador.'; end if;
  if (select master from perfis where user_id = p_user) and not eu_master() then raise exception 'Somente o administrador master pode alterar este acesso.'; end if;
  if p_papel is not null and p_papel not in ('admin','cuiaba','sp','socio','coleta') then raise exception 'Papel inválido.'; end if;
  update perfis set papel = p_papel where user_id = p_user;
end $$;

-- impede alterar a coluna master por update direto
create or replace function proteger_master()
returns trigger language plpgsql set search_path to 'public' as $$
begin
  if current_user in ('postgres','supabase_admin') then return new; end if;
  if tg_op = 'INSERT' then new.master := false;
  elsif new.master is distinct from old.master then raise exception 'Não é permitido alterar o administrador master.'; end if;
  return new;
end $$;
drop trigger if exists trg_proteger_master on perfis;
create trigger trg_proteger_master before insert or update on perfis for each row execute function proteger_master();
select 'ok' as resultado;
