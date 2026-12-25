-- ============================================================
-- Squad On 0.1.3 — schema v6: cache de capas de jogos (RAWG)
-- Supabase Dashboard > SQL Editor > cole tudo e execute.
-- Idempotente e sem apagar dados.
--
-- game_covers: nome normalizado -> nome oficial + capa.
-- Quem escreve é só a Edge Function game-cover (service_role,
-- que ignora RLS); o app logado só lê. Visitante não acessa.
-- A chave da RAWG fica como segredo da função
-- (RAWG_API_KEY), nunca no app, no Git ou na página.
-- Crédito exibido no app: "Capas dos jogos: RAWG".
-- ============================================================

create table if not exists public.game_covers (
  game_key text primary key,
  official_name text,
  cover_url text,
  release_year int,
  found boolean not null default false,
  updated_at timestamptz not null default now()
);
alter table public.game_covers add column if not exists official_name text;
alter table public.game_covers add column if not exists cover_url text;
alter table public.game_covers add column if not exists release_year int;
alter table public.game_covers add column if not exists found boolean not null default false;
alter table public.game_covers add column if not exists updated_at timestamptz not null default now();

alter table public.game_covers enable row level security;

drop policy if exists game_covers_select on public.game_covers;
create policy game_covers_select on public.game_covers
  for select to authenticated using (true);
-- sem policy de insert/update/delete: escrita só via service_role

revoke all on table public.game_covers from anon;
grant select on table public.game_covers to authenticated;
grant all on table public.game_covers to service_role;

-- capa só https (defesa em profundidade; app e função também conferem)
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'game_covers_cover_url_https') then
    alter table public.game_covers
      add constraint game_covers_cover_url_https
      check (cover_url is null or cover_url like 'https://%') not valid;
  end if;
end $$;

notify pgrst, 'reload schema';
