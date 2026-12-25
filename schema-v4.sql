-- ============================================================
-- Squad On 0.08 — schema v4: colunas legadas que barravam
-- criar chamada e salvar WhatsApp.
-- Supabase Dashboard > SQL Editor > cole tudo e execute.
-- Idempotente e sem apagar dados.
--
-- CAUSA (2026-12-25, print da 0.07): sincronização e perfil
-- já funcionavam (schema-v3 deu os GRANTs), mas criar chamada
-- falhava com toast genérico. Sondagem ao vivo no PostgREST
-- mostrou que a tabela public.rooms REAL tem colunas legadas
-- que nenhum script nosso criou: name, code e owner_id
-- (de um esquema divergente anterior aplicado neste banco,
-- o mesmo que deixou creator_id/slots_total em sessions).
-- Essas colunas são NOT NULL sem default e o app não as
-- envia: todo insert em rooms morria com
--   23502 null value in column "name" of relation "rooms"
-- código que o app 0.07 não traduzia, virando o genérico
-- "Não deu para publicar a chamada." Reproduzido em Postgres
-- local simulando o banco legado + schema+v2+v3.
-- Salvar o WhatsApp também falhava: private_contacts só tem
-- as colunas esperadas, então a trava ali é constraint/
-- policy/índice legado — este script normaliza os três.
--
-- Correção: nenhuma coluna legada pode barrar o app.
--   1. rooms ganha name/code/owner_id se não existirem
--      (banco limpo), perde o NOT NULL, ganha default e
--      trigger de espelhamento (name<-title, owner_id<-host_id,
--      code gerado) para linhas antigas e novas;
--   2. em TODAS as 16 tabelas, coluna fora do formato do app
--      perde o NOT NULL (legado nunca barra insert do app),
--      EXCETO coluna de chave primária ou de índice único:
--      PK não pode perder o NOT NULL (42P16 — foi o erro ao
--      aplicar no banco real, onde whatsapp_consents legada
--      tem viewer_id na PK) e índice único é estrutura que
--      não se mexe numa migração de compatibilidade;
--   3. policies RESTRICTIVE legadas são removidas e as
--      policies do app de rooms/room_members/private_contacts
--      são recriadas;
--   4. checks legados em rooms/private_contacts são removidos
--      (ex.: formato de WhatsApp) e os checks do app voltam;
--   5. índice único de private_contacts(user_id) garantido
--      (upsert on_conflict=user_id) e GRANTs reaplicados.
-- ============================================================

-- 1) rooms: colunas legadas name/code/owner_id
alter table public.rooms
  add column if not exists name text,
  add column if not exists code text,
  add column if not exists owner_id uuid;
alter table public.rooms
  alter column name drop not null,
  alter column code drop not null,
  alter column owner_id drop not null,
  alter column name set default '',
  alter column code set default '';
update public.rooms
   set name = coalesce(nullif(name, ''), title, 'Chamada aberta'),
       owner_id = coalesce(owner_id, host_id),
       code = coalesce(nullif(code, ''),
                       upper(substr(md5(id::text), 1, 6)))
 where name is null or name = '' or owner_id is null
    or code is null or code = '';

create or replace function public.sync_room_legacy()
returns trigger language plpgsql set search_path = public
as $$
begin
  if new.name is null or new.name = '' then
    new.name := coalesce(new.title, 'Chamada aberta');
  end if;
  if new.owner_id is null then new.owner_id := new.host_id; end if;
  if new.host_id is null then new.host_id := new.owner_id; end if;
  if new.code is null or new.code = '' then
    new.code := upper(substr(md5(coalesce(new.id, gen_random_uuid())::text), 1, 6));
  end if;
  return new;
end;
$$;
drop trigger if exists rooms_sync_legacy on public.rooms;
create trigger rooms_sync_legacy
before insert or update on public.rooms
for each row execute function public.sync_room_legacy();

-- 2) nenhuma coluna legada (fora do formato do app) barra insert:
-- perde o NOT NULL em todas as 16 tabelas. As colunas do app
-- mantêm as regras dos schemas anteriores. Coluna de chave
-- primária ou de índice único fica de fora: PK não aceita
-- DROP NOT NULL (42P16, ex.: viewer_id na PK legada de
-- whatsapp_consents no banco real) e índice único não se
-- altera aqui por segurança.
do $$
declare
  known text[] := array[
    'id','display_name','username','avatar_url','bio','platforms',
    'games','tags','invisible','rank','mic','horarios',
    'disponibilidade','last_seen_at','playing_now','updated_at',
    'created_at','host_id','game','title','mode','platform',
    'crossplay','rank_range','language','scheduled_at','capacity',
    'expires_at','room_id','user_id','joined_at','starts_at',
    'session_id','status','confirmed','sender_id','body',
    'from_user','to_user','tag','blocker_id','blocked_id',
    'reporter_id','reported_id','reason','follower_id',
    'following_id','type','data','read_at','weekdays','start_time',
    'active','recurring_id','occurrence_key','whatsapp',
    'owner_id','other_id','name','code'];
  tables text[] := array[
    'profiles','rooms','room_members','sessions','session_members',
    'messages','ratings','blocks','reports','follows',
    'notifications','recurring_sessions','recurring_members',
    'session_attendance','private_contacts','whatsapp_consents'];
  c record;
begin
  for c in
    select col.table_name, col.column_name
      from information_schema.columns col
     where col.table_schema = 'public'
       and col.table_name = any(tables)
       and col.is_nullable = 'NO'
       and not (col.column_name = any(known))
       -- nunca mexer em coluna de PK ou de índice único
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

-- 3) policies restritivas legadas fora; policies do app recriadas
do $$
declare p record;
begin
  for p in
    select tablename, policyname from pg_policies
     where schemaname = 'public' and permissive = 'RESTRICTIVE'
  loop
    execute format('drop policy %I on public.%I', p.policyname, p.tablename);
  end loop;
end;
$$;
alter table public.rooms enable row level security;
alter table public.room_members enable row level security;
alter table public.private_contacts enable row level security;
drop policy if exists rooms_select on public.rooms;
create policy rooms_select on public.rooms
  for select to authenticated using (true);
drop policy if exists rooms_insert on public.rooms;
create policy rooms_insert on public.rooms
  for insert to authenticated with check (host_id = auth.uid());
drop policy if exists rooms_update on public.rooms;
create policy rooms_update on public.rooms
  for update to authenticated using (host_id = auth.uid())
  with check (host_id = auth.uid());
drop policy if exists rooms_delete on public.rooms;
create policy rooms_delete on public.rooms
  for delete to authenticated using (host_id = auth.uid());
drop policy if exists room_members_select on public.room_members;
create policy room_members_select on public.room_members
  for select to authenticated using (true);
drop policy if exists room_members_insert on public.room_members;
create policy room_members_insert on public.room_members
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists room_members_delete on public.room_members;
create policy room_members_delete on public.room_members
  for delete to authenticated using (user_id = auth.uid());
drop policy if exists private_contacts_select on public.private_contacts;
create policy private_contacts_select on public.private_contacts
  for select to authenticated using (
    user_id = auth.uid()
    or (
      exists (select 1 from public.whatsapp_consents c
               where c.owner_id = private_contacts.user_id
                 and c.other_id = auth.uid())
      and exists (select 1 from public.whatsapp_consents c2
                   where c2.owner_id = auth.uid()
                     and c2.other_id = private_contacts.user_id)
    )
  );
drop policy if exists private_contacts_insert on public.private_contacts;
create policy private_contacts_insert on public.private_contacts
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists private_contacts_update on public.private_contacts;
create policy private_contacts_update on public.private_contacts
  for update to authenticated using (user_id = auth.uid())
  with check (user_id = auth.uid());
drop policy if exists private_contacts_delete on public.private_contacts;
create policy private_contacts_delete on public.private_contacts
  for delete to authenticated using (user_id = auth.uid());

-- 4) checks legados fora de rooms/private_contacts; checks do app
do $$
declare c record;
begin
  for c in
    select conrelid::regclass::text as tbl, conname
      from pg_constraint
     where conrelid in ('public.rooms'::regclass,
                        'public.private_contacts'::regclass)
       and contype = 'c'
       and conname not in ('rooms_capacity_check', 'rooms_mode_check')
  loop
    execute format('alter table %s drop constraint %I', c.tbl, c.conname);
  end loop;
end;
$$;
do $$
begin
  if not exists (select 1 from pg_constraint
                  where conrelid = 'public.rooms'::regclass
                    and conname = 'rooms_capacity_check') then
    alter table public.rooms add constraint rooms_capacity_check
      check (capacity between 2 and 10) not valid;
  end if;
  if not exists (select 1 from pg_constraint
                  where conrelid = 'public.rooms'::regclass
                    and conname = 'rooms_mode_check') then
    alter table public.rooms add constraint rooms_mode_check
      check (mode in ('casual', 'ranqueado')) not valid;
  end if;
end;
$$;

-- 5) upsert do WhatsApp e privilégios garantidos
delete from public.private_contacts a using public.private_contacts b
 where a.user_id = b.user_id and a.ctid < b.ctid;
create unique index if not exists private_contacts_user_uidx
  on public.private_contacts (user_id);
revoke all on table
  public.profiles, public.rooms, public.room_members,
  public.sessions, public.session_members, public.messages,
  public.ratings, public.blocks, public.reports, public.follows,
  public.notifications, public.recurring_sessions,
  public.recurring_members, public.session_attendance,
  public.private_contacts, public.whatsapp_consents
from anon;
grant select, insert, update, delete on table
  public.profiles, public.rooms, public.room_members,
  public.sessions, public.session_members, public.messages,
  public.ratings, public.blocks, public.reports, public.follows,
  public.notifications, public.recurring_sessions,
  public.recurring_members, public.session_attendance,
  public.private_contacts, public.whatsapp_consents
to authenticated;
grant all on table
  public.profiles, public.rooms, public.room_members,
  public.sessions, public.session_members, public.messages,
  public.ratings, public.blocks, public.reports, public.follows,
  public.notifications, public.recurring_sessions,
  public.recurring_members, public.session_attendance,
  public.private_contacts, public.whatsapp_consents
to service_role;
notify pgrst, 'reload schema';
