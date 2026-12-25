-- ============================================================
-- Squad On 0.03 — sincronização real entre telefones
-- Projeto Supabase: squad-on
--
-- Como aplicar: Supabase Dashboard > SQL Editor > cole este
-- arquivo inteiro e execute. É idempotente: pode rodar de novo
-- sem apagar dados (tabelas "if not exists", policies
-- recriadas, trigger/funções substituídos).
--
-- Segurança: RLS ligado em todas as tabelas. Só usuários
-- autenticados leem dados sociais; cada pessoa só escreve o
-- que é dela. Mensagens só para membros da sala/sessão
-- (incluindo o anfitrião).
--
-- Limitação conhecida (tags): o Postgres/RLS protege linhas,
-- não colunas individuais de forma prática aqui. A coluna
-- profiles.tags é legível por autenticados via API, embora o
-- app só mostre a tag para quem compartilha sala/sessão.
-- Não guarde segredo em tags; são apenas nomes públicos de
-- PSN/Xbox/Steam. Para esconder de verdade no servidor, uma
-- evolução futura pode mover tags para tabela própria com
-- policy de "compartilha sala/sessão".
-- ============================================================

create extension if not exists pgcrypto;

-- ---------- perfis ----------
create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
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

-- ---------- salas (chamadas) ----------
create table if not exists public.rooms (
  id uuid primary key default gen_random_uuid(),
  host_id uuid not null references public.profiles (id) on delete cascade,
  game text not null,
  title text not null,
  mode text not null default 'casual' check (mode in ('casual', 'ranqueado')),
  platform text not null default 'PC',
  crossplay boolean not null default false,
  rank_range text not null default 'Ouro',
  mic text not null default 'opcional',
  language text not null default 'PT-BR',
  scheduled_at timestamptz,
  capacity int not null default 4 check (capacity between 2 and 10),
  expires_at timestamptz not null default (now() + interval '2 hours'),
  created_at timestamptz not null default now()
);

create table if not exists public.room_members (
  room_id uuid not null references public.rooms (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (room_id, user_id)
);

-- ---------- sessões agendadas ----------
create table if not exists public.sessions (
  id uuid primary key default gen_random_uuid(),
  host_id uuid not null references public.profiles (id) on delete cascade,
  game text not null,
  title text not null,
  mode text not null default 'casual' check (mode in ('casual', 'ranqueado')),
  starts_at timestamptz not null,
  capacity int not null default 4 check (capacity between 2 and 10),
  created_at timestamptz not null default now()
);

create table if not exists public.session_members (
  session_id uuid not null references public.sessions (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  status text not null default 'confirmed'
    check (status in ('confirmed', 'waitlist', 'invited')),
  confirmed boolean not null default false,
  joined_at timestamptz not null default now(),
  primary key (session_id, user_id)
);

-- ---------- mensagens (sala ou sessão) ----------
create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  room_id uuid references public.rooms (id) on delete cascade,
  session_id uuid references public.sessions (id) on delete cascade,
  sender_id uuid not null references public.profiles (id) on delete cascade,
  body text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now(),
  check ((room_id is null) <> (session_id is null))
);

-- ---------- reputação, bloqueios e denúncias ----------
create table if not exists public.ratings (
  id uuid primary key default gen_random_uuid(),
  from_user uuid not null references public.profiles (id) on delete cascade,
  to_user uuid not null references public.profiles (id) on delete cascade,
  tag text not null check (tag in ('pontual', 'boa call', 'gente boa', 'abandonou', 'tóxico')),
  created_at timestamptz not null default now(),
  check (from_user <> to_user),
  unique (from_user, to_user, tag)
);

create table if not exists public.blocks (
  blocker_id uuid not null references public.profiles (id) on delete cascade,
  blocked_id uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  check (blocker_id <> blocked_id)
);

create table if not exists public.reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles (id) on delete cascade,
  reported_id uuid not null references public.profiles (id) on delete cascade,
  reason text not null,
  created_at timestamptz not null default now(),
  check (reporter_id <> reported_id)
);

-- índices úteis para as consultas do app
create index if not exists rooms_created_at_idx on public.rooms (created_at desc);
create index if not exists rooms_expires_at_idx on public.rooms (expires_at);
create index if not exists room_members_user_idx on public.room_members (user_id);
create index if not exists sessions_starts_at_idx on public.sessions (starts_at);
create index if not exists session_members_user_idx on public.session_members (user_id);
create index if not exists messages_room_idx on public.messages (room_id, created_at);
create index if not exists messages_session_idx on public.messages (session_id, created_at);
create index if not exists ratings_to_user_idx on public.ratings (to_user);

-- ---------- capacidade: ninguém entra além do limite ----------
create or replace function public.enforce_room_capacity()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  cap int;
  total int;
begin
  select capacity into cap from public.rooms where id = new.room_id for update;
  if cap is null then
    raise exception 'Sala não encontrada.';
  end if;
  select count(*) into total from public.room_members where room_id = new.room_id;
  if total >= cap then
    raise exception 'Esta sala já está cheia.';
  end if;
  return new;
end;
$$;

drop trigger if exists room_members_capacity on public.room_members;
create trigger room_members_capacity
before insert on public.room_members
for each row execute function public.enforce_room_capacity();

create or replace function public.enforce_session_capacity()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  cap int;
  total int;
begin
  -- convite e lista de espera não ocupam vaga
  if new.status <> 'confirmed' then
    return new;
  end if;
  select capacity into cap from public.sessions where id = new.session_id for update;
  if cap is null then
    raise exception 'Sessão não encontrada.';
  end if;
  select count(*) into total
    from public.session_members
   where session_id = new.session_id and status = 'confirmed';
  if total >= cap then
    raise exception 'Esta sessão já está cheia.';
  end if;
  return new;
end;
$$;

drop trigger if exists session_members_capacity on public.session_members;
create trigger session_members_capacity
before insert or update of status on public.session_members
for each row execute function public.enforce_session_capacity();

-- ---------- RLS ----------
alter table public.profiles enable row level security;
alter table public.rooms enable row level security;
alter table public.room_members enable row level security;
alter table public.sessions enable row level security;
alter table public.session_members enable row level security;
alter table public.messages enable row level security;
alter table public.ratings enable row level security;
alter table public.blocks enable row level security;
alter table public.reports enable row level security;

-- profiles: autenticados leem (app respeita "invisible"); dono escreve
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

-- rooms: autenticados leem; anfitrião cria/edita/apaga as suas
drop policy if exists rooms_select on public.rooms;
create policy rooms_select on public.rooms
  for select to authenticated using (true);
drop policy if exists rooms_insert on public.rooms;
create policy rooms_insert on public.rooms
  for insert to authenticated with check (host_id = auth.uid());
drop policy if exists rooms_update on public.rooms;
create policy rooms_update on public.rooms
  for update to authenticated using (host_id = auth.uid()) with check (host_id = auth.uid());
drop policy if exists rooms_delete on public.rooms;
create policy rooms_delete on public.rooms
  for delete to authenticated using (host_id = auth.uid());

-- room_members: autenticados leem; cada um entra/sai por si
drop policy if exists room_members_select on public.room_members;
create policy room_members_select on public.room_members
  for select to authenticated using (true);
drop policy if exists room_members_insert on public.room_members;
create policy room_members_insert on public.room_members
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists room_members_delete on public.room_members;
create policy room_members_delete on public.room_members
  for delete to authenticated using (user_id = auth.uid());

-- sessions: autenticados leem; anfitrião escreve as suas
drop policy if exists sessions_select on public.sessions;
create policy sessions_select on public.sessions
  for select to authenticated using (true);
drop policy if exists sessions_insert on public.sessions;
create policy sessions_insert on public.sessions
  for insert to authenticated with check (host_id = auth.uid());
drop policy if exists sessions_update on public.sessions;
create policy sessions_update on public.sessions
  for update to authenticated using (host_id = auth.uid()) with check (host_id = auth.uid());
drop policy if exists sessions_delete on public.sessions;
create policy sessions_delete on public.sessions
  for delete to authenticated using (host_id = auth.uid());

-- session_members: autenticados leem; a pessoa gerencia a própria
-- participação e o anfitrião pode convidar (status = 'invited')
drop policy if exists session_members_select on public.session_members;
create policy session_members_select on public.session_members
  for select to authenticated using (true);
drop policy if exists session_members_insert on public.session_members;
create policy session_members_insert on public.session_members
  for insert to authenticated with check (
    user_id = auth.uid()
    or (
      status = 'invited'
      and exists (
        select 1 from public.sessions s
         where s.id = session_id and s.host_id = auth.uid()
      )
    )
  );
drop policy if exists session_members_update on public.session_members;
create policy session_members_update on public.session_members
  for update to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());
drop policy if exists session_members_delete on public.session_members;
create policy session_members_delete on public.session_members
  for delete to authenticated using (
    user_id = auth.uid()
    or exists (
      select 1 from public.sessions s
       where s.id = session_id and s.host_id = auth.uid()
    )
  );

-- messages: só membros da sala/sessão (ou o anfitrião) leem e escrevem
drop policy if exists messages_select on public.messages;
create policy messages_select on public.messages
  for select to authenticated using (
    (
      room_id is not null and (
        exists (select 1 from public.room_members rm
                 where rm.room_id = messages.room_id and rm.user_id = auth.uid())
        or exists (select 1 from public.rooms r
                    where r.id = messages.room_id and r.host_id = auth.uid())
      )
    )
    or (
      session_id is not null and (
        exists (select 1 from public.session_members sm
                 where sm.session_id = messages.session_id
                   and sm.user_id = auth.uid()
                   and sm.status in ('confirmed', 'waitlist'))
        or exists (select 1 from public.sessions s
                    where s.id = messages.session_id and s.host_id = auth.uid())
      )
    )
  );
drop policy if exists messages_insert on public.messages;
create policy messages_insert on public.messages
  for insert to authenticated with check (
    sender_id = auth.uid()
    and (
      (
        room_id is not null and (
          exists (select 1 from public.room_members rm
                   where rm.room_id = messages.room_id and rm.user_id = auth.uid())
          or exists (select 1 from public.rooms r
                      where r.id = messages.room_id and r.host_id = auth.uid())
        )
      )
      or (
        session_id is not null and (
          exists (select 1 from public.session_members sm
                   where sm.session_id = messages.session_id
                     and sm.user_id = auth.uid()
                     and sm.status in ('confirmed', 'waitlist'))
          or exists (select 1 from public.sessions s
                      where s.id = messages.session_id and s.host_id = auth.uid())
        )
      )
    )
  );
drop policy if exists messages_delete on public.messages;
create policy messages_delete on public.messages
  for delete to authenticated using (sender_id = auth.uid());

-- ratings: autenticados leem; cada um avalia/apaga só as suas
drop policy if exists ratings_select on public.ratings;
create policy ratings_select on public.ratings
  for select to authenticated using (true);
drop policy if exists ratings_insert on public.ratings;
create policy ratings_insert on public.ratings
  for insert to authenticated with check (from_user = auth.uid());
drop policy if exists ratings_delete on public.ratings;
create policy ratings_delete on public.ratings
  for delete to authenticated using (from_user = auth.uid());

-- blocks: só o dono vê e gerencia os próprios bloqueios
drop policy if exists blocks_select on public.blocks;
create policy blocks_select on public.blocks
  for select to authenticated using (blocker_id = auth.uid());
drop policy if exists blocks_insert on public.blocks;
create policy blocks_insert on public.blocks
  for insert to authenticated with check (blocker_id = auth.uid());
drop policy if exists blocks_delete on public.blocks;
create policy blocks_delete on public.blocks
  for delete to authenticated using (blocker_id = auth.uid());

-- reports: quem denunciou pode ver as próprias; ninguém lê as dos outros
drop policy if exists reports_select on public.reports;
create policy reports_select on public.reports
  for select to authenticated using (reporter_id = auth.uid());
drop policy if exists reports_insert on public.reports;
create policy reports_insert on public.reports
  for insert to authenticated with check (reporter_id = auth.uid());

-- ---------- Realtime ----------
-- Adiciona as tabelas à publicação do Supabase Realtime.
-- (O bloco ignora o erro se a tabela já estiver publicada.)
do $$
declare
  t text;
begin
  foreach t in array array[
    'profiles', 'rooms', 'room_members', 'messages', 'session_members'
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
