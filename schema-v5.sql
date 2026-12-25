-- ============================================================
-- Squad On 0.1.0 — schema v5: admin, push, erros e moderação
-- Supabase Dashboard > SQL Editor > cole tudo e execute.
-- Idempotente e sem apagar dados (rodar de novo não quebra).
--
-- O que entra:
--   1. public.is_admin(): true só para o e-mail do admin
--      (claim "email" do JWT). Para TROCAR o admin, edite o
--      e-mail dentro da função abaixo e rode este script de
--      novo (create or replace). Lembre de trocar também o
--      ADMIN_EMAIL em app/assets/config.js — lá é só para a
--      interface mostrar/esconder a área de moderação; quem
--      protege de verdade é esta função + RLS.
--   2. device_tokens: token de push de cada aparelho. Cada
--      pessoa gerencia os próprios; admin só lê (para saber
--      quantos aparelhos existem / depurar envio).
--   3. error_reports: erros do app enviados pelo cliente.
--      Logado insere (com o próprio user_id ou null, para
--      erro antes do login terminar); só admin lê/resolve/
--      apaga. O app sanitiza o texto antes de enviar
--      (sync.js sanitizeErrorReport), mas nada aqui confia
--      nisso para autorização.
--   4. Moderação: reports ganha status/reviewed_at/
--      reviewed_by; quem denunciou vê as próprias denúncias,
--      admin vê todas, revisa (update) e apaga. Admin também
--      pode apagar qualquer chamada (rooms_delete). Bloquear
--      continua sendo ação da própria pessoa: o admin bloqueia
--      como ele mesmo (blocker_id = auth.uid()), sem bloqueio
--      "em nome do sistema".
--
-- Lições aplicadas (não repetir os bugs):
--   - v3: RLS sem GRANT = 42501. Toda tabela nova/tocada aqui
--     recebe grant authenticated + revoke anon +
--     grant service_role, explicitamente.
--   - v4: nenhuma coluna nova NOT NULL sem default, e o banco
--     real pode ter colunas legadas: tudo com
--     "add column if not exists", defaults reaplicados e
--     coluna legada desconhecida (fora de PK/índice único)
--     perde o NOT NULL para nunca barrar insert do app.
-- ============================================================

-- ---------- 1) quem é admin ----------
-- security definer + stable: pode ser usada nas policies sem
-- recursão de RLS. auth.jwt() lê o claim do token da requisição;
-- sem login (ou sem claim email) retorna false, nunca null.
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(lower(auth.jwt() ->> 'email') = 'daniimarquesg@gmail.com', false);
$$;
-- Só quem está logado (policies rodam como authenticated) e o
-- backend podem executar; visitante nem isso.
revoke all on function public.is_admin() from public;
revoke all on function public.is_admin() from anon;
grant execute on function public.is_admin() to authenticated;
grant execute on function public.is_admin() to service_role;

-- ---------- 2) tokens de push ----------
create table if not exists public.device_tokens (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles (id) on delete cascade,
  token text,
  platform text default 'android',
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  unique (token)
);
-- Migração: se a tabela já existia (legada/divergente), garante
-- cada coluna sem exigir nada de linhas antigas.
alter table public.device_tokens
  add column if not exists id uuid default gen_random_uuid(),
  add column if not exists user_id uuid,
  add column if not exists token text,
  add column if not exists platform text default 'android',
  add column if not exists created_at timestamptz default now(),
  add column if not exists updated_at timestamptz default now();
alter table public.device_tokens
  alter column id set default gen_random_uuid(),
  alter column platform set default 'android',
  alter column created_at set default now(),
  alter column updated_at set default now();
-- FK do user_id se a coluna veio de migração sem ela.
-- NOT VALID: não falha por linha órfã antiga, mas vale para
-- insert/update novo.
do $$
begin
  if not exists (select 1 from pg_constraint
                  where conrelid = 'public.device_tokens'::regclass
                    and conname = 'device_tokens_user_id_fkey') then
    alter table public.device_tokens
      add constraint device_tokens_user_id_fkey
      foreign key (user_id) references public.profiles (id)
      on delete cascade not valid;
  end if;
end;
$$;
-- Token repetido (aparelho que trocou de conta, registro duplo):
-- fica a linha mais recente antes de garantir o único, para o
-- upsert on_conflict=token do app funcionar.
delete from public.device_tokens a using public.device_tokens b
 where a.token is not null
   and a.token = b.token
   and (coalesce(a.updated_at, a.created_at, '-infinity'::timestamptz), a.ctid)
     < (coalesce(b.updated_at, b.created_at, '-infinity'::timestamptz), b.ctid);
create unique index if not exists device_tokens_token_uidx
  on public.device_tokens (token);
create index if not exists device_tokens_user_idx
  on public.device_tokens (user_id);

-- ---------- 3) relatórios de erro do app ----------
create table if not exists public.error_reports (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles (id) on delete set null,
  app_version text default '',
  kind text default 'erro',
  message text default '',
  stack text default '',
  context text default '',
  resolved boolean default false,
  created_at timestamptz default now()
);
alter table public.error_reports
  add column if not exists id uuid default gen_random_uuid(),
  add column if not exists user_id uuid,
  add column if not exists app_version text default '',
  add column if not exists kind text default 'erro',
  add column if not exists message text default '',
  add column if not exists stack text default '',
  add column if not exists context text default '',
  add column if not exists resolved boolean default false,
  add column if not exists created_at timestamptz default now();
alter table public.error_reports
  alter column id set default gen_random_uuid(),
  alter column app_version set default '',
  alter column kind set default 'erro',
  alter column message set default '',
  alter column stack set default '',
  alter column context set default '',
  alter column resolved set default false,
  alter column created_at set default now();
do $$
begin
  if not exists (select 1 from pg_constraint
                  where conrelid = 'public.error_reports'::regclass
                    and conname = 'error_reports_user_id_fkey') then
    alter table public.error_reports
      add constraint error_reports_user_id_fkey
      foreign key (user_id) references public.profiles (id)
      on delete set null not valid;
  end if;
end;
$$;
create index if not exists error_reports_created_at_idx
  on public.error_reports (created_at desc);
create index if not exists error_reports_open_idx
  on public.error_reports (created_at desc)
  where resolved is not true;

-- ---------- 4) moderação em reports ----------
alter table public.reports
  add column if not exists status text default 'pendente',
  add column if not exists reviewed_at timestamptz,
  add column if not exists reviewed_by uuid;
alter table public.reports
  alter column status set default 'pendente';
update public.reports
   set status = 'pendente'
 where status is null or status = '';
do $$
begin
  if not exists (select 1 from pg_constraint
                  where conrelid = 'public.reports'::regclass
                    and conname = 'reports_reviewed_by_fkey') then
    alter table public.reports
      add constraint reports_reviewed_by_fkey
      foreign key (reviewed_by) references public.profiles (id)
      on delete set null not valid;
  end if;
end;
$$;
create index if not exists reports_status_created_idx
  on public.reports (status, created_at desc);

-- Coluna legada desconhecida nas tabelas novas nunca barra o
-- insert do app (lição v4): perde o NOT NULL, exceto coluna de
-- chave primária ou de índice único.
do $$
declare
  known text[] := array[
    'id','user_id','token','platform','created_at','updated_at',
    'app_version','kind','message','stack','context','resolved'];
  tables text[] := array['device_tokens', 'error_reports'];
  c record;
begin
  for c in
    select col.table_name, col.column_name
      from information_schema.columns col
     where col.table_schema = 'public'
       and col.table_name = any(tables)
       and col.is_nullable = 'NO'
       and not (col.column_name = any(known))
       and not exists (
         select 1
           from pg_index idx
           join pg_class tbl on tbl.oid = idx.indrelid
           join pg_namespace nsp on nsp.oid = tbl.relnamespace
           join pg_attribute att
             on att.attrelid = tbl.oid
            and att.attnum = any(idx.indkey)
          where nsp.nspname = 'public'
            and tbl.relname = col.table_name
            and att.attname = col.column_name
            and (idx.indisprimary or idx.indisunique)
       )
  loop
    execute format('alter table public.%I alter column %I drop not null',
                   c.table_name, c.column_name);
  end loop;
end;
$$;

-- ---------- RLS + policies ----------
alter table public.device_tokens enable row level security;
alter table public.error_reports enable row level security;
alter table public.reports enable row level security;
alter table public.rooms enable row level security;
alter table public.blocks enable row level security;

-- Policy RESTRICTIVE legada nestas tabelas derrubaria até o
-- admin (policies permissivas são OR, restritivas são AND).
do $$
declare p record;
begin
  for p in
    select tablename, policyname from pg_policies
     where schemaname = 'public' and permissive = 'RESTRICTIVE'
       and tablename in ('device_tokens', 'error_reports',
                         'reports', 'rooms', 'blocks')
  loop
    execute format('drop policy %I on public.%I', p.policyname, p.tablename);
  end loop;
end;
$$;

-- device_tokens: dono gerencia os próprios; admin só lê.
drop policy if exists device_tokens_select on public.device_tokens;
create policy device_tokens_select on public.device_tokens
  for select to authenticated
  using (user_id = auth.uid() or public.is_admin());
drop policy if exists device_tokens_insert on public.device_tokens;
create policy device_tokens_insert on public.device_tokens
  for insert to authenticated
  with check (user_id = auth.uid());
drop policy if exists device_tokens_update on public.device_tokens;
create policy device_tokens_update on public.device_tokens
  for update to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());
drop policy if exists device_tokens_delete on public.device_tokens;
create policy device_tokens_delete on public.device_tokens
  for delete to authenticated
  using (user_id = auth.uid());

-- error_reports: logado insere como ele mesmo ou anônimo
-- (user_id null); ler/resolver/apagar é só do admin.
drop policy if exists error_reports_select on public.error_reports;
create policy error_reports_select on public.error_reports
  for select to authenticated
  using (public.is_admin());
drop policy if exists error_reports_insert on public.error_reports;
create policy error_reports_insert on public.error_reports
  for insert to authenticated
  with check (user_id is null or user_id = auth.uid());
drop policy if exists error_reports_update on public.error_reports;
create policy error_reports_update on public.error_reports
  for update to authenticated
  using (public.is_admin())
  with check (public.is_admin());
drop policy if exists error_reports_delete on public.error_reports;
create policy error_reports_delete on public.error_reports
  for delete to authenticated
  using (public.is_admin());

-- reports: quem denunciou vê as próprias; admin vê, revisa
-- (status/reviewed_at/reviewed_by) e apaga qualquer uma.
drop policy if exists reports_select on public.reports;
create policy reports_select on public.reports
  for select to authenticated
  using (reporter_id = auth.uid() or public.is_admin());
drop policy if exists reports_insert on public.reports;
create policy reports_insert on public.reports
  for insert to authenticated
  with check (reporter_id = auth.uid());
drop policy if exists reports_update on public.reports;
create policy reports_update on public.reports
  for update to authenticated
  using (public.is_admin())
  with check (public.is_admin());
drop policy if exists reports_delete on public.reports;
create policy reports_delete on public.reports
  for delete to authenticated
  using (public.is_admin());

-- rooms: anfitrião apaga a própria chamada; admin apaga
-- qualquer uma (moderação). Demais policies de rooms ficam
-- como estão (schema-v4).
drop policy if exists rooms_delete on public.rooms;
create policy rooms_delete on public.rooms
  for delete to authenticated
  using (host_id = auth.uid() or public.is_admin());

-- blocks: bloquear continua próprio — inclusive o admin, que
-- bloqueia como ele mesmo, não em nome do sistema.
drop policy if exists blocks_insert on public.blocks;
create policy blocks_insert on public.blocks
  for insert to authenticated
  with check (blocker_id = auth.uid());

-- ---------- privilégios (lição v3: sempre os três) ----------
revoke all on table
  public.device_tokens, public.error_reports,
  public.reports, public.rooms, public.blocks
from anon;
grant select, insert, update, delete on table
  public.device_tokens, public.error_reports,
  public.reports, public.rooms, public.blocks
to authenticated;
grant all on table
  public.device_tokens, public.error_reports,
  public.reports, public.rooms, public.blocks
to service_role;

-- recarrega o cache de schema do PostgREST
notify pgrst, 'reload schema';
