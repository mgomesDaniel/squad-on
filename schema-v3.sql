-- ============================================================
-- Squad On 0.07 — schema v3: PRIVILÉGIOS (GRANTs) que faltavam
-- Supabase Dashboard > SQL Editor > cole tudo e execute.
-- Idempotente e sem apagar dados.
--
-- CAUSA DO BUG (2026-12-25): as tabelas foram criadas pelos
-- scripts schema.sql/schema-v2.sql, mas NENHUM script deu
-- GRANT para os papéis da API (anon/authenticated). No
-- Postgres, RLS não basta: sem privilégio de tabela, toda
-- leitura/escrita via PostgREST falha com
--   42501 "permission denied for table ..."
-- Foi isso que o Daniel viu: "Não deu para salvar seu perfil
-- no servidor" e "Não deu para publicar a chamada", logado e
-- com internet. Confirmado ao vivo nas 16 tabelas (401/42501
-- com a chave publishable; payloads do app sem erro de coluna).
--
-- Correção: dar SELECT/INSERT/UPDATE/DELETE ao papel
-- `authenticated` nas 16 tabelas (quem restringe as LINHAS
-- continua sendo o RLS/policies já criados), nenhum acesso
-- ao `anon` (visitante não lê dados reais) e acesso total ao
-- `service_role`. Também ajusta os privilégios padrão para
-- tabelas futuras criadas no schema public.
-- ============================================================

-- garante que o RLS continua ligado (defesa em profundidade)
alter table public.profiles enable row level security;
alter table public.rooms enable row level security;
alter table public.room_members enable row level security;
alter table public.sessions enable row level security;
alter table public.session_members enable row level security;
alter table public.messages enable row level security;
alter table public.ratings enable row level security;
alter table public.blocks enable row level security;
alter table public.reports enable row level security;
alter table public.follows enable row level security;
alter table public.notifications enable row level security;
alter table public.recurring_sessions enable row level security;
alter table public.recurring_members enable row level security;
alter table public.session_attendance enable row level security;
alter table public.private_contacts enable row level security;
alter table public.whatsapp_consents enable row level security;

-- visitante (anon) não acessa dados reais
revoke all on table
  public.profiles, public.rooms, public.room_members,
  public.sessions, public.session_members, public.messages,
  public.ratings, public.blocks, public.reports, public.follows,
  public.notifications, public.recurring_sessions,
  public.recurring_members, public.session_attendance,
  public.private_contacts, public.whatsapp_consents
from anon;

-- usuário logado: privilégio de tabela; o RLS decide as linhas
grant select, insert, update, delete on table
  public.profiles, public.rooms, public.room_members,
  public.sessions, public.session_members, public.messages,
  public.ratings, public.blocks, public.reports, public.follows,
  public.notifications, public.recurring_sessions,
  public.recurring_members, public.session_attendance,
  public.private_contacts, public.whatsapp_consents
to authenticated;

-- backend/admin do Supabase
grant all on table
  public.profiles, public.rooms, public.room_members,
  public.sessions, public.session_members, public.messages,
  public.ratings, public.blocks, public.reports, public.follows,
  public.notifications, public.recurring_sessions,
  public.recurring_members, public.session_attendance,
  public.private_contacts, public.whatsapp_consents
to service_role;

-- tabelas futuras no schema public já nascem acessíveis à API
alter default privileges in schema public
  grant select, insert, update, delete on tables to authenticated;
alter default privileges in schema public
  grant all on tables to service_role;

-- recarrega o cache de schema do PostgREST
notify pgrst, 'reload schema';
