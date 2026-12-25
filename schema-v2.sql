-- ============================================================
-- Squad On 0.05 — schema v2 (rodar DEPOIS do schema.sql)
-- Supabase Dashboard > SQL Editor > cole tudo e execute.
-- Idempotente e sem apagar dados: colunas/tabelas "if not
-- exists", policies/triggers recriados.
--
-- Novidades: presença (last_seen_at/playing_now), amigos
-- (follows), notificações (notifications + triggers),
-- squad fixo recorrente (recurring_sessions) e anti-furão
-- (session_attendance).
-- ============================================================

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
