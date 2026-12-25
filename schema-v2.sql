-- ============================================================
-- Squad On 0.05 — schema v2 (rodar DEPOIS do schema.sql)
-- Supabase Dashboard > SQL Editor > cole tudo e execute.
-- Idempotente e sem apagar dados. Começa com uma MIGRAÇÃO
-- robusta (banco divergente: creator_id/slots_total, sem
-- status) e depois recria policies/triggers.
--
-- Novidades: presença (last_seen_at/playing_now), amigos
-- (follows), notificações (notifications + triggers),
-- squad fixo recorrente (recurring_sessions) e anti-furão
-- (session_attendance).
-- ============================================================

-- ============================================================
-- MIGRAÇÃO ROBUSTA (2026-12-25): o banco real divergiu dos
-- scripts — recurring_sessions/sessions tinham creator_id e
-- slots_total em vez de host_id/capacity, e session_members
-- não tinha status (erro 42703 ao reaplicar). Esta seção roda
-- ANTES de qualquer policy/trigger e deixa o banco no formato
-- que o app lê/escreve, sem apagar dados:
--   1. cria as tabelas se não existirem (formato do app);
--   2. adiciona toda coluna faltante (add column if not exists);
--   3. backfill host_id<-creator_id e capacity<-slots_total
--      quando as colunas legadas existem;
--   4. espelha host_id<->creator_id e capacity<->slots_total
--      via trigger, para inserts do app (que só mandam
--      host_id/capacity) não quebrarem em coluna legada
--      NOT NULL, e vice-versa;
--   5. normaliza valores, remove duplicados de chaves de
--      junção, garante índices únicos, FKs (NOT VALID, para
--      não falhar com linha antiga órfã) e checks.
-- ============================================================

create extension if not exists pgcrypto;

-- 1) tabelas no formato do app, se ainda não existirem
create table if not exists public.profiles (
  id uuid primary key,
  display_name text not null default 'Jogador',
  username text,
  avatar_url text,
  bio text not null default '',
  platforms jsonb not null default '[]'::jsonb,
  games jsonb not null default '[]'::jsonb,
  tags jsonb not null default '{}'::jsonb,
  invisible boolean not null default false,
  rank text not null default 'Ouro',
  mic text not null default 'opcional',
  horarios text not null default '',
  disponibilidade text not null default '',
  updated_at timestamptz not null default now()
);
create table if not exists public.rooms (
  id uuid primary key default gen_random_uuid(),
  host_id uuid references public.profiles (id) on delete cascade,
  game text not null default 'Jogo',
  title text not null default 'Chamada aberta, cola com a gente!',
  mode text not null default 'casual',
  platform text not null default 'PC',
  crossplay boolean not null default false,
  rank_range text not null default 'Ouro',
  mic text not null default 'opcional',
  language text not null default 'PT-BR',
  scheduled_at timestamptz,
  capacity int not null default 4,
  expires_at timestamptz not null default (now() + interval '2 hours'),
  created_at timestamptz not null default now()
);
create table if not exists public.room_members (
  room_id uuid references public.rooms (id) on delete cascade,
  user_id uuid references public.profiles (id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (room_id, user_id)
);
create table if not exists public.sessions (
  id uuid primary key default gen_random_uuid(),
  host_id uuid references public.profiles (id) on delete cascade,
  game text not null default 'Jogo',
  title text not null default 'Sessão aberta, cola com a gente!',
  mode text not null default 'casual',
  starts_at timestamptz not null default now(),
  capacity int not null default 4,
  created_at timestamptz not null default now()
);
create table if not exists public.session_members (
  session_id uuid references public.sessions (id) on delete cascade,
  user_id uuid references public.profiles (id) on delete cascade,
  status text not null default 'confirmed',
  confirmed boolean not null default false,
  joined_at timestamptz not null default now(),
  primary key (session_id, user_id)
);
create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  room_id uuid references public.rooms (id) on delete cascade,
  session_id uuid references public.sessions (id) on delete cascade,
  sender_id uuid references public.profiles (id) on delete cascade,
  body text not null default '',
  created_at timestamptz not null default now()
);
create table if not exists public.ratings (
  id uuid primary key default gen_random_uuid(),
  from_user uuid references public.profiles (id) on delete cascade,
  to_user uuid references public.profiles (id) on delete cascade,
  tag text not null default 'gente boa',
  created_at timestamptz not null default now()
);
create table if not exists public.blocks (
  blocker_id uuid references public.profiles (id) on delete cascade,
  blocked_id uuid references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id)
);
create table if not exists public.reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid references public.profiles (id) on delete cascade,
  reported_id uuid references public.profiles (id) on delete cascade,
  reason text not null default '',
  created_at timestamptz not null default now()
);
create table if not exists public.follows (
  follower_id uuid references public.profiles (id) on delete cascade,
  following_id uuid references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (follower_id, following_id)
);
create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles (id) on delete cascade,
  type text not null default 'info',
  title text not null default '',
  body text not null default '',
  data jsonb not null default '{}'::jsonb,
  read_at timestamptz,
  created_at timestamptz not null default now()
);
create table if not exists public.recurring_sessions (
  id uuid primary key default gen_random_uuid(),
  host_id uuid references public.profiles (id) on delete cascade,
  game text not null default 'Jogo',
  title text not null default 'Squad fixo',
  mode text not null default 'casual',
  weekdays int[] not null default '{}',
  start_time time not null default '20:00',
  capacity int not null default 4,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists public.recurring_members (
  recurring_id uuid references public.recurring_sessions (id) on delete cascade,
  user_id uuid references public.profiles (id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (recurring_id, user_id)
);
create table if not exists public.session_attendance (
  id uuid primary key default gen_random_uuid(),
  occurrence_key text not null default '',
  session_id uuid references public.sessions (id) on delete cascade,
  recurring_id uuid references public.recurring_sessions (id) on delete cascade,
  user_id uuid references public.profiles (id) on delete cascade,
  status text not null default 'confirmed',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.private_contacts (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  whatsapp text not null default '',
  updated_at timestamptz not null default now()
);
create table if not exists public.whatsapp_consents (
  owner_id uuid references public.profiles (id) on delete cascade,
  other_id uuid references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (owner_id, other_id)
);

-- 2) colunas faltantes em tabelas que já existiam divergentes
-- (sem NOT NULL aqui: o backfill/normalização vem em seguida)
alter table public.profiles
  add column if not exists display_name text,
  add column if not exists username text,
  add column if not exists avatar_url text,
  add column if not exists bio text,
  add column if not exists platforms jsonb,
  add column if not exists games jsonb,
  add column if not exists tags jsonb,
  add column if not exists invisible boolean,
  add column if not exists rank text,
  add column if not exists mic text,
  add column if not exists horarios text,
  add column if not exists disponibilidade text,
  add column if not exists last_seen_at timestamptz,
  add column if not exists playing_now text,
  add column if not exists updated_at timestamptz;
alter table public.rooms
  add column if not exists host_id uuid,
  add column if not exists game text,
  add column if not exists title text,
  add column if not exists mode text,
  add column if not exists platform text,
  add column if not exists crossplay boolean,
  add column if not exists rank_range text,
  add column if not exists mic text,
  add column if not exists language text,
  add column if not exists scheduled_at timestamptz,
  add column if not exists capacity int,
  add column if not exists expires_at timestamptz,
  add column if not exists created_at timestamptz;
alter table public.room_members
  add column if not exists room_id uuid,
  add column if not exists user_id uuid,
  add column if not exists joined_at timestamptz;
alter table public.sessions
  add column if not exists host_id uuid,
  add column if not exists game text,
  add column if not exists title text,
  add column if not exists mode text,
  add column if not exists starts_at timestamptz,
  add column if not exists capacity int,
  add column if not exists created_at timestamptz;
alter table public.session_members
  add column if not exists session_id uuid,
  add column if not exists user_id uuid,
  add column if not exists status text,
  add column if not exists confirmed boolean,
  add column if not exists joined_at timestamptz;
alter table public.messages
  add column if not exists room_id uuid,
  add column if not exists session_id uuid,
  add column if not exists sender_id uuid,
  add column if not exists body text,
  add column if not exists created_at timestamptz;
alter table public.ratings
  add column if not exists from_user uuid,
  add column if not exists to_user uuid,
  add column if not exists tag text,
  add column if not exists created_at timestamptz;
alter table public.blocks
  add column if not exists blocker_id uuid,
  add column if not exists blocked_id uuid,
  add column if not exists created_at timestamptz;
alter table public.reports
  add column if not exists reporter_id uuid,
  add column if not exists reported_id uuid,
  add column if not exists reason text,
  add column if not exists created_at timestamptz;
alter table public.follows
  add column if not exists follower_id uuid,
  add column if not exists following_id uuid,
  add column if not exists created_at timestamptz;
alter table public.notifications
  add column if not exists user_id uuid,
  add column if not exists type text,
  add column if not exists title text,
  add column if not exists body text,
  add column if not exists data jsonb,
  add column if not exists read_at timestamptz,
  add column if not exists created_at timestamptz;
alter table public.recurring_sessions
  add column if not exists host_id uuid,
  add column if not exists game text,
  add column if not exists title text,
  add column if not exists mode text,
  add column if not exists weekdays int[],
  add column if not exists start_time time,
  add column if not exists capacity int,
  add column if not exists active boolean,
  add column if not exists created_at timestamptz;
alter table public.recurring_members
  add column if not exists recurring_id uuid,
  add column if not exists user_id uuid,
  add column if not exists joined_at timestamptz;
alter table public.session_attendance
  add column if not exists occurrence_key text,
  add column if not exists session_id uuid,
  add column if not exists recurring_id uuid,
  add column if not exists user_id uuid,
  add column if not exists status text,
  add column if not exists created_at timestamptz,
  add column if not exists updated_at timestamptz;
alter table public.private_contacts
  add column if not exists user_id uuid,
  add column if not exists whatsapp text,
  add column if not exists updated_at timestamptz;
alter table public.whatsapp_consents
  add column if not exists owner_id uuid,
  add column if not exists other_id uuid,
  add column if not exists created_at timestamptz;

-- 3) backfill a partir das colunas legadas, se existirem
do $$
declare
  t text;
  has_creator boolean;
  has_slots boolean;
begin
  foreach t in array array['rooms', 'sessions', 'recurring_sessions']
  loop
    select exists (select 1 from information_schema.columns
                    where table_schema = 'public' and table_name = t
                      and column_name = 'creator_id')
      into has_creator;
    select exists (select 1 from information_schema.columns
                    where table_schema = 'public' and table_name = t
                      and column_name = 'slots_total')
      into has_slots;
    if has_creator then
      execute format(
        'update public.%I set host_id = creator_id where host_id is null and creator_id is not null', t);
      execute format(
        'update public.%I set creator_id = host_id where creator_id is null and host_id is not null', t);
      -- coluna legada não pode barrar insert do app (só host_id)
      execute format('alter table public.%I alter column creator_id drop not null', t);
    end if;
    if has_slots then
      execute format(
        'update public.%I set capacity = slots_total where capacity is null and slots_total is not null', t);
      execute format(
        'update public.%I set slots_total = capacity where slots_total is null and capacity is not null', t);
      execute format('alter table public.%I alter column slots_total drop not null', t);
    end if;
  end loop;
end;
$$;

-- 4) espelhamento host_id<->creator_id e capacity<->slots_total
create or replace function public.sync_host_creator()
returns trigger language plpgsql set search_path = public
as $$
begin
  if tg_op = 'UPDATE' and new.host_id is distinct from old.host_id
     and new.host_id is not null then
    new.creator_id := new.host_id;
  elsif tg_op = 'UPDATE' and new.creator_id is distinct from old.creator_id
     and new.creator_id is not null then
    new.host_id := new.creator_id;
  else
    if new.host_id is null then new.host_id := new.creator_id; end if;
    if new.creator_id is null then new.creator_id := new.host_id; end if;
  end if;
  return new;
end;
$$;
create or replace function public.sync_capacity_slots()
returns trigger language plpgsql set search_path = public
as $$
begin
  if tg_op = 'UPDATE' and new.capacity is distinct from old.capacity
     and new.capacity is not null then
    new.slots_total := new.capacity;
  elsif tg_op = 'UPDATE' and new.slots_total is distinct from old.slots_total
     and new.slots_total is not null then
    new.capacity := new.slots_total;
  else
    if new.capacity is null then new.capacity := new.slots_total; end if;
    if new.slots_total is null then new.slots_total := new.capacity; end if;
  end if;
  return new;
end;
$$;
do $$
declare
  t text;
begin
  foreach t in array array['rooms', 'sessions', 'recurring_sessions']
  loop
    if exists (select 1 from information_schema.columns
                where table_schema = 'public' and table_name = t
                  and column_name = 'creator_id') then
      execute format('drop trigger if exists %I on public.%I',
                     t || '_sync_host_creator', t);
      execute format(
        'create trigger %I before insert or update on public.%I '
        'for each row execute function public.sync_host_creator()',
        t || '_sync_host_creator', t);
    end if;
    if exists (select 1 from information_schema.columns
                where table_schema = 'public' and table_name = t
                  and column_name = 'slots_total') then
      execute format('drop trigger if exists %I on public.%I',
                     t || '_sync_capacity_slots', t);
      execute format(
        'create trigger %I before insert or update on public.%I '
        'for each row execute function public.sync_capacity_slots()',
        t || '_sync_capacity_slots', t);
    end if;
  end loop;
end;
$$;

-- 5) normalização de valores e defaults (sem apagar dados)
update public.profiles set
  display_name = coalesce(nullif(display_name, ''), 'Jogador'),
  bio = coalesce(bio, ''), platforms = coalesce(platforms, '[]'::jsonb),
  games = coalesce(games, '[]'::jsonb), tags = coalesce(tags, '{}'::jsonb),
  invisible = coalesce(invisible, false), rank = coalesce(rank, 'Ouro'),
  mic = coalesce(mic, 'opcional'), horarios = coalesce(horarios, ''),
  disponibilidade = coalesce(disponibilidade, ''),
  playing_now = coalesce(playing_now, ''),
  updated_at = coalesce(updated_at, now());
update public.rooms set
  game = coalesce(nullif(game, ''), 'Jogo'),
  title = coalesce(nullif(title, ''), 'Chamada aberta, cola com a gente!'),
  mode = case when mode in ('casual', 'ranqueado') then mode else 'casual' end,
  platform = coalesce(platform, 'PC'),
  crossplay = coalesce(crossplay, false),
  rank_range = coalesce(rank_range, 'Ouro'),
  mic = coalesce(mic, 'opcional'), language = coalesce(language, 'PT-BR'),
  capacity = least(10, greatest(2, coalesce(capacity, 4))),
  expires_at = coalesce(expires_at, now() + interval '2 hours'),
  created_at = coalesce(created_at, now());
update public.room_members set joined_at = coalesce(joined_at, now());
update public.sessions set
  game = coalesce(nullif(game, ''), 'Jogo'),
  title = coalesce(nullif(title, ''), 'Sessão aberta, cola com a gente!'),
  mode = case when mode in ('casual', 'ranqueado') then mode else 'casual' end,
  starts_at = coalesce(starts_at, now()),
  capacity = least(10, greatest(2, coalesce(capacity, 4))),
  created_at = coalesce(created_at, now());
update public.session_members set
  status = case when status in ('confirmed', 'waitlist', 'invited')
                then status else 'confirmed' end,
  confirmed = coalesce(confirmed, false),
  joined_at = coalesce(joined_at, now());
update public.messages set body = coalesce(body, ''),
  created_at = coalesce(created_at, now());
update public.ratings set tag = coalesce(nullif(tag, ''), 'gente boa'),
  created_at = coalesce(created_at, now());
update public.blocks set created_at = coalesce(created_at, now());
update public.reports set reason = coalesce(reason, ''),
  created_at = coalesce(created_at, now());
update public.follows set created_at = coalesce(created_at, now());
update public.notifications set
  type = coalesce(type, 'info'), title = coalesce(title, ''),
  body = coalesce(body, ''), data = coalesce(data, '{}'::jsonb),
  created_at = coalesce(created_at, now());
update public.recurring_sessions set
  game = coalesce(nullif(game, ''), 'Jogo'),
  title = coalesce(nullif(title, ''), 'Squad fixo'),
  mode = case when mode in ('casual', 'ranqueado') then mode else 'casual' end,
  weekdays = coalesce(weekdays, '{}'::int[]),
  start_time = coalesce(start_time, '20:00'::time),
  capacity = least(10, greatest(2, coalesce(capacity, 4))),
  active = coalesce(active, true),
  created_at = coalesce(created_at, now());
update public.recurring_members set joined_at = coalesce(joined_at, now());
update public.session_attendance set
  occurrence_key = coalesce(occurrence_key, ''),
  status = case when status in ('confirmed', 'present', 'absent')
                then status else 'confirmed' end,
  created_at = coalesce(created_at, now()),
  updated_at = coalesce(updated_at, now());
update public.private_contacts set whatsapp = coalesce(whatsapp, ''),
  updated_at = coalesce(updated_at, now());
update public.whatsapp_consents set created_at = coalesce(created_at, now());

-- defaults para inserts futuros do app
alter table public.profiles
  alter column display_name set default 'Jogador',
  alter column bio set default '', alter column platforms set default '[]'::jsonb,
  alter column games set default '[]'::jsonb, alter column tags set default '{}'::jsonb,
  alter column invisible set default false, alter column rank set default 'Ouro',
  alter column mic set default 'opcional', alter column horarios set default '',
  alter column disponibilidade set default '', alter column playing_now set default '',
  alter column updated_at set default now();
alter table public.rooms
  alter column game set default 'Jogo',
  alter column title set default 'Chamada aberta, cola com a gente!',
  alter column mode set default 'casual', alter column platform set default 'PC',
  alter column crossplay set default false, alter column rank_range set default 'Ouro',
  alter column mic set default 'opcional', alter column language set default 'PT-BR',
  alter column capacity set default 4,
  alter column expires_at set default (now() + interval '2 hours'),
  alter column created_at set default now();
alter table public.room_members alter column joined_at set default now();
alter table public.sessions
  alter column game set default 'Jogo',
  alter column title set default 'Sessão aberta, cola com a gente!',
  alter column mode set default 'casual', alter column starts_at set default now(),
  alter column capacity set default 4, alter column created_at set default now();
alter table public.session_members
  alter column status set default 'confirmed',
  alter column confirmed set default false,
  alter column joined_at set default now();
alter table public.messages
  alter column body set default '', alter column created_at set default now();
alter table public.ratings
  alter column tag set default 'gente boa', alter column created_at set default now();
alter table public.blocks alter column created_at set default now();
alter table public.reports
  alter column reason set default '', alter column created_at set default now();
alter table public.follows alter column created_at set default now();
alter table public.notifications
  alter column type set default 'info', alter column title set default '',
  alter column body set default '', alter column data set default '{}'::jsonb,
  alter column created_at set default now();
alter table public.recurring_sessions
  alter column game set default 'Jogo', alter column title set default 'Squad fixo',
  alter column mode set default 'casual', alter column weekdays set default '{}'::int[],
  alter column start_time set default '20:00'::time,
  alter column capacity set default 4, alter column active set default true,
  alter column created_at set default now();
alter table public.recurring_members alter column joined_at set default now();
alter table public.session_attendance
  alter column occurrence_key set default '',
  alter column status set default 'confirmed',
  alter column created_at set default now(), alter column updated_at set default now();
alter table public.private_contacts
  alter column whatsapp set default '', alter column updated_at set default now();
alter table public.whatsapp_consents alter column created_at set default now();

-- 6) ids nulos/duplicados e chaves únicas que o app pressupõe
-- (upsert on_conflict=id / user_id / occurrence_key,user_id)
do $$
declare t text;
begin
  foreach t in array array['profiles', 'rooms', 'sessions', 'messages',
                           'ratings', 'reports', 'notifications',
                           'recurring_sessions', 'session_attendance']
  loop
    if exists (select 1 from information_schema.columns
                where table_schema = 'public' and table_name = t
                  and column_name = 'id') then
      execute format('update public.%I set id = gen_random_uuid() where id is null', t);
      execute format(
        'delete from public.%I a using public.%I b '
        'where a.id = b.id and a.ctid > b.ctid', t, t);
      execute format('create unique index if not exists %I on public.%I (id)',
                     t || '_id_uidx', t);
    end if;
  end loop;
end;
$$;
delete from public.room_members a using public.room_members b
 where a.room_id = b.room_id and a.user_id = b.user_id and a.ctid > b.ctid;
delete from public.session_members a using public.session_members b
 where a.session_id = b.session_id and a.user_id = b.user_id and a.ctid > b.ctid;
delete from public.recurring_members a using public.recurring_members b
 where a.recurring_id = b.recurring_id and a.user_id = b.user_id and a.ctid > b.ctid;
delete from public.follows a using public.follows b
 where a.follower_id = b.follower_id and a.following_id = b.following_id
   and a.ctid > b.ctid;
delete from public.blocks a using public.blocks b
 where a.blocker_id = b.blocker_id and a.blocked_id = b.blocked_id
   and a.ctid > b.ctid;
delete from public.whatsapp_consents a using public.whatsapp_consents b
 where a.owner_id = b.owner_id and a.other_id = b.other_id and a.ctid > b.ctid;
delete from public.session_attendance a using public.session_attendance b
 where a.occurrence_key = b.occurrence_key and a.user_id = b.user_id
   and a.ctid > b.ctid;
delete from public.private_contacts a using public.private_contacts b
 where a.user_id = b.user_id and a.ctid < b.ctid; -- fica o mais recente
create unique index if not exists room_members_pair_uidx
  on public.room_members (room_id, user_id);
create unique index if not exists session_members_pair_uidx
  on public.session_members (session_id, user_id);
create unique index if not exists recurring_members_pair_uidx
  on public.recurring_members (recurring_id, user_id);
create unique index if not exists follows_pair_uidx
  on public.follows (follower_id, following_id);
create unique index if not exists blocks_pair_uidx
  on public.blocks (blocker_id, blocked_id);
create unique index if not exists whatsapp_consents_pair_uidx
  on public.whatsapp_consents (owner_id, other_id);
create unique index if not exists session_attendance_key_uidx
  on public.session_attendance (occurrence_key, user_id);
create unique index if not exists private_contacts_user_uidx
  on public.private_contacts (user_id);

-- índices de consulta
create index if not exists rooms_created_at_idx on public.rooms (created_at desc);
create index if not exists rooms_expires_at_idx on public.rooms (expires_at);
create index if not exists room_members_user_idx on public.room_members (user_id);
create index if not exists sessions_starts_at_idx on public.sessions (starts_at);
create index if not exists session_members_user_idx on public.session_members (user_id);
create index if not exists messages_room_idx on public.messages (room_id, created_at);
create index if not exists messages_session_idx on public.messages (session_id, created_at);
create index if not exists ratings_to_user_idx on public.ratings (to_user);
create index if not exists follows_following_idx on public.follows (following_id);
create index if not exists notifications_user_idx
  on public.notifications (user_id, created_at desc);
create index if not exists attendance_user_idx on public.session_attendance (user_id);

-- 7) FKs e checks faltantes (NOT VALID: valem para linhas
-- novas sem falhar por dado antigo; nada é apagado)
do $$
declare
  fk record;
begin
  for fk in
    select * from (values
      ('rooms', 'host_id', 'profiles'),
      ('room_members', 'room_id', 'rooms'),
      ('room_members', 'user_id', 'profiles'),
      ('sessions', 'host_id', 'profiles'),
      ('session_members', 'session_id', 'sessions'),
      ('session_members', 'user_id', 'profiles'),
      ('messages', 'room_id', 'rooms'),
      ('messages', 'session_id', 'sessions'),
      ('messages', 'sender_id', 'profiles'),
      ('ratings', 'from_user', 'profiles'),
      ('ratings', 'to_user', 'profiles'),
      ('blocks', 'blocker_id', 'profiles'),
      ('blocks', 'blocked_id', 'profiles'),
      ('reports', 'reporter_id', 'profiles'),
      ('reports', 'reported_id', 'profiles'),
      ('follows', 'follower_id', 'profiles'),
      ('follows', 'following_id', 'profiles'),
      ('notifications', 'user_id', 'profiles'),
      ('recurring_sessions', 'host_id', 'profiles'),
      ('recurring_members', 'recurring_id', 'recurring_sessions'),
      ('recurring_members', 'user_id', 'profiles'),
      ('session_attendance', 'session_id', 'sessions'),
      ('session_attendance', 'recurring_id', 'recurring_sessions'),
      ('session_attendance', 'user_id', 'profiles'),
      ('private_contacts', 'user_id', 'profiles'),
      ('whatsapp_consents', 'owner_id', 'profiles'),
      ('whatsapp_consents', 'other_id', 'profiles')
    ) as v(tbl, col, ref)
  loop
    if not exists (
      select 1 from pg_constraint c
       where c.conrelid = ('public.' || fk.tbl)::regclass
         and c.contype = 'f'
         and c.conkey = array[(
           select attnum from pg_attribute
            where attrelid = c.conrelid and attname = fk.col)]
    ) then
      execute format(
        'alter table public.%I add constraint %I foreign key (%I) '
        'references public.%I (id) on delete cascade not valid',
        fk.tbl, fk.tbl || '_' || fk.col || '_fk', fk.col, fk.ref);
    end if;
  end loop;
end;
$$;
do $$
declare
  ck record;
begin
  for ck in
    select * from (values
      ('rooms', 'rooms_capacity_check', 'capacity between 2 and 10'),
      ('rooms', 'rooms_mode_check', 'mode in (''casual'', ''ranqueado'')'),
      ('sessions', 'sessions_capacity_check', 'capacity between 2 and 10'),
      ('sessions', 'sessions_mode_check', 'mode in (''casual'', ''ranqueado'')'),
      ('session_members', 'session_members_status_check',
       'status in (''confirmed'', ''waitlist'', ''invited'')'),
      ('recurring_sessions', 'recurring_sessions_capacity_check',
       'capacity between 2 and 10'),
      ('recurring_sessions', 'recurring_sessions_mode_check',
       'mode in (''casual'', ''ranqueado'')'),
      ('session_attendance', 'session_attendance_status_check',
       'status in (''confirmed'', ''present'', ''absent'')'),
      ('follows', 'follows_no_self_check', 'follower_id <> following_id'),
      ('whatsapp_consents', 'whatsapp_consents_no_self_check',
       'owner_id <> other_id')
    ) as v(tbl, cname, expr)
  loop
    if not exists (select 1 from pg_constraint
                    where conrelid = ('public.' || ck.tbl)::regclass
                      and conname = ck.cname) then
      execute format('alter table public.%I add constraint %I check (%s) not valid',
                     ck.tbl, ck.cname, ck.expr);
    end if;
  end loop;
end;
$$;

-- 8) capacidade de sala/sessão (triggers do schema.sql,
-- recriados aqui porque as colunas agora existem com certeza)
create or replace function public.enforce_room_capacity()
returns trigger language plpgsql security definer set search_path = public
as $$
declare cap int; total int;
begin
  select capacity into cap from public.rooms where id = new.room_id for update;
  if cap is null then raise exception 'Sala não encontrada.'; end if;
  select count(*) into total from public.room_members where room_id = new.room_id;
  if total >= cap then raise exception 'Esta sala já está cheia.'; end if;
  return new;
end;
$$;
drop trigger if exists room_members_capacity on public.room_members;
create trigger room_members_capacity
before insert on public.room_members
for each row execute function public.enforce_room_capacity();

create or replace function public.enforce_session_capacity()
returns trigger language plpgsql security definer set search_path = public
as $$
declare cap int; total int;
begin
  if new.status <> 'confirmed' then return new; end if;
  select capacity into cap from public.sessions where id = new.session_id for update;
  if cap is null then raise exception 'Sessão não encontrada.'; end if;
  select count(*) into total from public.session_members
   where session_id = new.session_id and status = 'confirmed';
  if total >= cap then raise exception 'Esta sessão já está cheia.'; end if;
  return new;
end;
$$;
drop trigger if exists session_members_capacity on public.session_members;
create trigger session_members_capacity
before insert or update of status on public.session_members
for each row execute function public.enforce_session_capacity();

-- 9) RLS das tabelas base (mesmas policies do schema.sql;
-- recriadas porque num banco divergente elas podem não existir
-- ou apontar para colunas que só agora foram garantidas)
alter table public.profiles enable row level security;
alter table public.rooms enable row level security;
alter table public.room_members enable row level security;
alter table public.sessions enable row level security;
alter table public.session_members enable row level security;
alter table public.messages enable row level security;
alter table public.ratings enable row level security;
alter table public.blocks enable row level security;
alter table public.reports enable row level security;

drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles
  for select to authenticated using (true);
drop policy if exists profiles_insert on public.profiles;
create policy profiles_insert on public.profiles
  for insert to authenticated with check (id = auth.uid());
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles
  for update to authenticated using (id = auth.uid()) with check (id = auth.uid());
drop policy if exists profiles_delete on public.profiles;
create policy profiles_delete on public.profiles
  for delete to authenticated using (id = auth.uid());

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

drop policy if exists sessions_select on public.sessions;
create policy sessions_select on public.sessions
  for select to authenticated using (true);
drop policy if exists sessions_insert on public.sessions;
create policy sessions_insert on public.sessions
  for insert to authenticated with check (host_id = auth.uid());
drop policy if exists sessions_update on public.sessions;
create policy sessions_update on public.sessions
  for update to authenticated using (host_id = auth.uid())
  with check (host_id = auth.uid());
drop policy if exists sessions_delete on public.sessions;
create policy sessions_delete on public.sessions
  for delete to authenticated using (host_id = auth.uid());

drop policy if exists session_members_select on public.session_members;
create policy session_members_select on public.session_members
  for select to authenticated using (true);
drop policy if exists session_members_insert on public.session_members;
create policy session_members_insert on public.session_members
  for insert to authenticated with check (
    user_id = auth.uid()
    or (status = 'invited' and exists (
      select 1 from public.sessions s
       where s.id = session_id and s.host_id = auth.uid()))
  );
drop policy if exists session_members_update on public.session_members;
create policy session_members_update on public.session_members
  for update to authenticated using (user_id = auth.uid())
  with check (user_id = auth.uid());
drop policy if exists session_members_delete on public.session_members;
create policy session_members_delete on public.session_members
  for delete to authenticated using (
    user_id = auth.uid()
    or exists (select 1 from public.sessions s
                where s.id = session_id and s.host_id = auth.uid())
  );

drop policy if exists messages_select on public.messages;
create policy messages_select on public.messages
  for select to authenticated using (
    (room_id is not null and (
      exists (select 1 from public.room_members rm
               where rm.room_id = messages.room_id and rm.user_id = auth.uid())
      or exists (select 1 from public.rooms r
                  where r.id = messages.room_id and r.host_id = auth.uid())))
    or (session_id is not null and (
      exists (select 1 from public.session_members sm
               where sm.session_id = messages.session_id
                 and sm.user_id = auth.uid()
                 and sm.status in ('confirmed', 'waitlist'))
      or exists (select 1 from public.sessions s
                  where s.id = messages.session_id and s.host_id = auth.uid())))
  );
drop policy if exists messages_insert on public.messages;
create policy messages_insert on public.messages
  for insert to authenticated with check (
    sender_id = auth.uid()
    and ((room_id is not null and (
      exists (select 1 from public.room_members rm
               where rm.room_id = messages.room_id and rm.user_id = auth.uid())
      or exists (select 1 from public.rooms r
                  where r.id = messages.room_id and r.host_id = auth.uid())))
    or (session_id is not null and (
      exists (select 1 from public.session_members sm
               where sm.session_id = messages.session_id
                 and sm.user_id = auth.uid()
                 and sm.status in ('confirmed', 'waitlist'))
      or exists (select 1 from public.sessions s
                  where s.id = messages.session_id and s.host_id = auth.uid()))))
  );
drop policy if exists messages_delete on public.messages;
create policy messages_delete on public.messages
  for delete to authenticated using (sender_id = auth.uid());

drop policy if exists ratings_select on public.ratings;
create policy ratings_select on public.ratings
  for select to authenticated using (true);
drop policy if exists ratings_insert on public.ratings;
create policy ratings_insert on public.ratings
  for insert to authenticated with check (from_user = auth.uid());
drop policy if exists ratings_delete on public.ratings;
create policy ratings_delete on public.ratings
  for delete to authenticated using (from_user = auth.uid());

drop policy if exists blocks_select on public.blocks;
create policy blocks_select on public.blocks
  for select to authenticated using (blocker_id = auth.uid());
drop policy if exists blocks_insert on public.blocks;
create policy blocks_insert on public.blocks
  for insert to authenticated with check (blocker_id = auth.uid());
drop policy if exists blocks_delete on public.blocks;
create policy blocks_delete on public.blocks
  for delete to authenticated using (blocker_id = auth.uid());

drop policy if exists reports_select on public.reports;
create policy reports_select on public.reports
  for select to authenticated using (reporter_id = auth.uid());
drop policy if exists reports_insert on public.reports;
create policy reports_insert on public.reports
  for insert to authenticated with check (reporter_id = auth.uid());

-- Realtime das tabelas base (as do v2 entram mais abaixo)
do $$
declare t text;
begin
  foreach t in array array['profiles', 'rooms', 'room_members',
                           'messages', 'session_members']
  loop
    begin
      execute format('alter publication supabase_realtime add table public.%I', t);
    exception
      when duplicate_object then null;
      when undefined_object then null;
    end;
  end loop;
end;
$$;


-- ---------- presença no perfil ----------
alter table public.profiles add column if not exists last_seen_at timestamptz;
alter table public.profiles add column if not exists playing_now text not null default '';

-- ---------- amigos (seguir) ----------
create table if not exists public.follows (
  follower_id uuid not null references public.profiles (id) on delete cascade,
  following_id uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (follower_id, following_id),
  check (follower_id <> following_id)
);
create index if not exists follows_following_idx on public.follows (following_id);

-- ---------- notificações ----------
create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  type text not null default 'info',
  title text not null,
  body text not null default '',
  data jsonb not null default '{}'::jsonb,
  read_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists notifications_user_idx
  on public.notifications (user_id, created_at desc);

-- ---------- squad fixo recorrente ----------
create table if not exists public.recurring_sessions (
  id uuid primary key default gen_random_uuid(),
  host_id uuid not null references public.profiles (id) on delete cascade,
  game text not null,
  title text not null,
  mode text not null default 'casual' check (mode in ('casual', 'ranqueado')),
  weekdays int[] not null default '{}', -- 0=domingo ... 6=sábado
  start_time time not null default '20:00',
  capacity int not null default 4 check (capacity between 2 and 10),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

-- membros do squad fixo (quem participa toda semana)
create table if not exists public.recurring_members (
  recurring_id uuid not null references public.recurring_sessions (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (recurring_id, user_id)
);

-- ---------- anti-furão: presença por ocorrência ----------
-- occurrence_key: 'session:<uuid>:<data>' ou 'recurring:<uuid>:<data>'
create table if not exists public.session_attendance (
  id uuid primary key default gen_random_uuid(),
  occurrence_key text not null,
  session_id uuid references public.sessions (id) on delete cascade,
  recurring_id uuid references public.recurring_sessions (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  status text not null check (status in ('confirmed', 'present', 'absent')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (occurrence_key, user_id)
);
create index if not exists attendance_user_idx on public.session_attendance (user_id);

-- ---------- RLS ----------
alter table public.follows enable row level security;
alter table public.notifications enable row level security;
alter table public.recurring_sessions enable row level security;
alter table public.recurring_members enable row level security;
alter table public.session_attendance enable row level security;

drop policy if exists follows_select on public.follows;
create policy follows_select on public.follows
  for select to authenticated using (true);
drop policy if exists follows_insert on public.follows;
create policy follows_insert on public.follows
  for insert to authenticated with check (follower_id = auth.uid());
drop policy if exists follows_delete on public.follows;
create policy follows_delete on public.follows
  for delete to authenticated using (follower_id = auth.uid());

-- notificações: só o dono lê/marca como lida; inserção direta
-- só para si mesmo (avisos para outra pessoa vêm dos triggers,
-- para ninguém conseguir encher a caixa de outro de spam).
drop policy if exists notifications_select on public.notifications;
create policy notifications_select on public.notifications
  for select to authenticated using (user_id = auth.uid());
drop policy if exists notifications_insert on public.notifications;
create policy notifications_insert on public.notifications
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists notifications_update on public.notifications;
create policy notifications_update on public.notifications
  for update to authenticated using (user_id = auth.uid())
  with check (user_id = auth.uid());
drop policy if exists notifications_delete on public.notifications;
create policy notifications_delete on public.notifications
  for delete to authenticated using (user_id = auth.uid());

drop policy if exists recurring_select on public.recurring_sessions;
create policy recurring_select on public.recurring_sessions
  for select to authenticated using (true);
drop policy if exists recurring_insert on public.recurring_sessions;
create policy recurring_insert on public.recurring_sessions
  for insert to authenticated with check (host_id = auth.uid());
drop policy if exists recurring_update on public.recurring_sessions;
create policy recurring_update on public.recurring_sessions
  for update to authenticated using (host_id = auth.uid())
  with check (host_id = auth.uid());
drop policy if exists recurring_delete on public.recurring_sessions;
create policy recurring_delete on public.recurring_sessions
  for delete to authenticated using (host_id = auth.uid());

drop policy if exists recurring_members_select on public.recurring_members;
create policy recurring_members_select on public.recurring_members
  for select to authenticated using (true);
drop policy if exists recurring_members_insert on public.recurring_members;
create policy recurring_members_insert on public.recurring_members
  for insert to authenticated with check (
    user_id = auth.uid()
    or exists (select 1 from public.recurring_sessions r
                where r.id = recurring_id and r.host_id = auth.uid())
  );
drop policy if exists recurring_members_delete on public.recurring_members;
create policy recurring_members_delete on public.recurring_members
  for delete to authenticated using (
    user_id = auth.uid()
    or exists (select 1 from public.recurring_sessions r
                where r.id = recurring_id and r.host_id = auth.uid())
  );

-- presença: autenticados leem (reputação pública); cada um
-- registra a própria e o anfitrião pode marcar a do squad.
drop policy if exists attendance_select on public.session_attendance;
create policy attendance_select on public.session_attendance
  for select to authenticated using (true);
drop policy if exists attendance_insert on public.session_attendance;
create policy attendance_insert on public.session_attendance
  for insert to authenticated with check (
    user_id = auth.uid()
    or exists (select 1 from public.sessions s
                where s.id = session_id and s.host_id = auth.uid())
    or exists (select 1 from public.recurring_sessions r
                where r.id = recurring_id and r.host_id = auth.uid())
  );
drop policy if exists attendance_update on public.session_attendance;
create policy attendance_update on public.session_attendance
  for update to authenticated using (
    user_id = auth.uid()
    or exists (select 1 from public.sessions s
                where s.id = session_id and s.host_id = auth.uid())
    or exists (select 1 from public.recurring_sessions r
                where r.id = recurring_id and r.host_id = auth.uid())
  ) with check (
    user_id = auth.uid()
    or exists (select 1 from public.sessions s
                where s.id = session_id and s.host_id = auth.uid())
    or exists (select 1 from public.recurring_sessions r
                where r.id = recurring_id and r.host_id = auth.uid())
  );
drop policy if exists attendance_delete on public.session_attendance;
create policy attendance_delete on public.session_attendance
  for delete to authenticated using (user_id = auth.uid());

-- ---------- triggers de notificação ----------
create or replace function public.notify_user(
  p_user uuid, p_type text, p_title text, p_body text, p_data jsonb
) returns void
language plpgsql security definer set search_path = public
as $$
begin
  if p_user is null then return; end if;
  insert into public.notifications (user_id, type, title, body, data)
  values (p_user, p_type, p_title, coalesce(p_body, ''), coalesce(p_data, '{}'::jsonb));
exception when others then
  null; -- notificação nunca pode quebrar a ação principal
end;
$$;

-- convite para sessão
create or replace function public.on_session_invite()
returns trigger language plpgsql security definer set search_path = public
as $$
declare v_game text; v_host text;
begin
  if new.status = 'invited' then
    select s.game, p.display_name into v_game, v_host
      from public.sessions s
      join public.profiles p on p.id = s.host_id
     where s.id = new.session_id;
    perform public.notify_user(new.user_id, 'invite',
      'Convite para jogar ' || coalesce(v_game, ''),
      coalesce(v_host, 'Alguém') || ' convidou você para uma sessão. Veja na Agenda.',
      jsonb_build_object('session_id', new.session_id));
  end if;
  return new;
end;
$$;
drop trigger if exists session_members_invite_notify on public.session_members;
create trigger session_members_invite_notify
after insert on public.session_members
for each row execute function public.on_session_invite();

-- vaga abriu: alguém confirmado saiu e há lista de espera
create or replace function public.on_session_vacancy()
returns trigger language plpgsql security definer set search_path = public
as $$
declare v_next uuid; v_game text;
begin
  if old.status = 'confirmed' then
    select user_id into v_next from public.session_members
     where session_id = old.session_id and status = 'waitlist'
     order by joined_at asc limit 1;
    if v_next is not null then
      select game into v_game from public.sessions where id = old.session_id;
      perform public.notify_user(v_next, 'vacancy',
        'Abriu vaga em ' || coalesce(v_game, 'uma sessão'),
        'Você é o próximo da lista de espera. Entra lá na Agenda para garantir!',
        jsonb_build_object('session_id', old.session_id));
    end if;
  end if;
  return old;
end;
$$;
drop trigger if exists session_members_vacancy_notify on public.session_members;
create trigger session_members_vacancy_notify
after delete on public.session_members
for each row execute function public.on_session_vacancy();

-- vaga abriu em sala: avisa quem segue o anfitrião
create or replace function public.on_room_vacancy()
returns trigger language plpgsql security definer set search_path = public
as $$
declare v_host uuid; v_game text; v_name text; r record;
begin
  select host_id, game into v_host, v_game from public.rooms where id = old.room_id;
  if v_host is null or old.user_id = v_host then return old; end if;
  select display_name into v_name from public.profiles where id = v_host;
  for r in select follower_id from public.follows where following_id = v_host loop
    perform public.notify_user(r.follower_id, 'vacancy',
      'Vaga aberta com ' || coalesce(v_name, 'seu amigo'),
      'Abriu uma vaga na sala de ' || coalesce(v_game, 'jogo') || '. Corre no Explorar!',
      jsonb_build_object('room_id', old.room_id));
  end loop;
  return old;
end;
$$;
drop trigger if exists room_members_vacancy_notify on public.room_members;
create trigger room_members_vacancy_notify
after delete on public.room_members
for each row execute function public.on_room_vacancy();

-- novo seguidor
create or replace function public.on_new_follower()
returns trigger language plpgsql security definer set search_path = public
as $$
declare v_name text;
begin
  select display_name into v_name from public.profiles where id = new.follower_id;
  perform public.notify_user(new.following_id, 'follow',
    coalesce(v_name, 'Alguém') || ' começou a seguir você',
    'Veja o perfil e convide para jogar junto.',
    jsonb_build_object('follower_id', new.follower_id));
  return new;
end;
$$;
drop trigger if exists follows_notify on public.follows;
create trigger follows_notify
after insert on public.follows
for each row execute function public.on_new_follower();

-- ---------- Realtime ----------
do $$
declare t text;
begin
  foreach t in array array[
    'follows', 'notifications', 'recurring_sessions',
    'recurring_members', 'session_attendance', 'sessions'
  ]
  loop
    begin
      execute format('alter publication supabase_realtime add table public.%I', t);
    exception
      when duplicate_object then null;
      when undefined_object then null;
    end;
  end loop;
end;
$$;

-- ---------- WhatsApp com consentimento mútuo ----------
-- O número fica em tabela privada: RLS só libera para o dono
-- e para quem tiver consentimento DOS DOIS lados registrado.
create table if not exists public.private_contacts (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  whatsapp text not null default '',
  updated_at timestamptz not null default now()
);
create table if not exists public.whatsapp_consents (
  owner_id uuid not null references public.profiles (id) on delete cascade,
  other_id uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (owner_id, other_id),
  check (owner_id <> other_id)
);
alter table public.private_contacts enable row level security;
alter table public.whatsapp_consents enable row level security;

drop policy if exists whatsapp_consents_select on public.whatsapp_consents;
create policy whatsapp_consents_select on public.whatsapp_consents
  for select to authenticated using (owner_id = auth.uid() or other_id = auth.uid());
drop policy if exists whatsapp_consents_insert on public.whatsapp_consents;
create policy whatsapp_consents_insert on public.whatsapp_consents
  for insert to authenticated with check (
    owner_id = auth.uid()
    and exists (select 1 from public.follows f
                 where f.follower_id = owner_id and f.following_id = other_id)
    and exists (select 1 from public.follows f2
                 where f2.follower_id = other_id and f2.following_id = owner_id)
  );
drop policy if exists whatsapp_consents_delete on public.whatsapp_consents;
create policy whatsapp_consents_delete on public.whatsapp_consents
  for delete to authenticated using (owner_id = auth.uid());

drop policy if exists private_contacts_select on public.private_contacts;
create policy private_contacts_select on public.private_contacts
  for select to authenticated using (
    user_id = auth.uid()
    or (
      exists (select 1 from public.whatsapp_consents c
               where c.owner_id = private_contacts.user_id and c.other_id = auth.uid())
      and exists (select 1 from public.whatsapp_consents c2
               where c2.owner_id = auth.uid() and c2.other_id = private_contacts.user_id)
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

do $$
declare t text;
begin
  foreach t in array array['whatsapp_consents']
  loop
    begin
      execute format('alter publication supabase_realtime add table public.%I', t);
    exception
      when duplicate_object then null;
      when undefined_object then null;
    end;
  end loop;
end;
$$;

-- pedido de WhatsApp avisa a outra pessoa (trigger, sem spam direto)
create or replace function public.on_whatsapp_consent()
returns trigger language plpgsql security definer set search_path = public
as $$
declare v_name text;
begin
  select display_name into v_name from public.profiles where id = new.owner_id;
  perform public.notify_user(new.other_id, 'whatsapp_request',
    'Pedido de WhatsApp',
    coalesce(v_name, 'Um amigo') || ' quer trocar WhatsApp com você no Squad On. O número só aparece se os dois aceitarem.',
    jsonb_build_object('from_id', new.owner_id));
  return new;
end;
$$;
drop trigger if exists whatsapp_consents_notify on public.whatsapp_consents;
create trigger whatsapp_consents_notify
after insert on public.whatsapp_consents
for each row execute function public.on_whatsapp_consent();

-- capacidade do squad fixo: ninguém entra além do limite
create or replace function public.enforce_recurring_capacity()
returns trigger language plpgsql security definer set search_path = public
as $$
declare cap int; total int;
begin
  select capacity into cap from public.recurring_sessions where id = new.recurring_id for update;
  if cap is null then raise exception 'Squad fixo não encontrado.'; end if;
  select count(*) into total from public.recurring_members where recurring_id = new.recurring_id;
  -- o anfitrião conta como membro mesmo sem linha em recurring_members
  if not exists (select 1 from public.recurring_members m
                  join public.recurring_sessions r on r.id = m.recurring_id
                 where m.recurring_id = new.recurring_id and m.user_id = r.host_id) then
    total := total + 1;
  end if;
  if total >= cap then raise exception 'Este squad fixo já está cheio.'; end if;
  return new;
end;
$$;
drop trigger if exists recurring_members_capacity on public.recurring_members;
create trigger recurring_members_capacity
before insert on public.recurring_members
for each row execute function public.enforce_recurring_capacity();
