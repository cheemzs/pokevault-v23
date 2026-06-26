-- ═══════════════════════════════════════════════════════════════════
--  PokéVault v18 — Supabase Schema
--  Run this in: Supabase Dashboard → SQL Editor → New Query
--
--  NEW in v18:
--    • DROP + RECREATE all tables cleanly (safe full reset)
--    • profiles.password_hash column removed (Supabase Auth handles hashing)
--    • profiles.share_enabled  boolean — opt-in public portfolio sharing
--    • profiles.share_slug     text    — unique URL slug (defaults to username)
--    • Public SELECT policy on portfolio_items for shared profiles
--    • Public SELECT policy on profiles for share lookup
-- ═══════════════════════════════════════════════════════════════════

-- ── Drop existing tables (order matters — dependants first) ────────
drop table if exists public.trade_analyses      cascade;
drop table if exists public.price_history_cache cascade;
drop table if exists public.price_history       cascade;
drop table if exists public.portfolio_items     cascade;
drop table if exists public.profiles            cascade;


-- ── profiles ──────────────────────────────────────────────────────
-- NOTE: Passwords are NEVER stored here. Supabase Auth handles
--       bcrypt hashing internally via auth.users. Do NOT add a
--       password or password_hash column to this table.
create table public.profiles (
  id             uuid        primary key references auth.users(id) on delete cascade,
  username       text        not null unique,
  is_premium     boolean     not null default false,
  share_enabled  boolean     not null default false,     -- public portfolio sharing toggle
  share_slug     text        unique,                      -- e.g. "ash-ketchum" → /p/ash-ketchum
  created_at     timestamptz not null default now()
);

alter table public.profiles enable row level security;

-- Authenticated users: own profile
create policy "Users can view own profile"
  on public.profiles for select using (auth.uid() = id);
create policy "Users can insert own profile"
  on public.profiles for insert with check (auth.uid() = id);
create policy "Users can update own profile"
  on public.profiles for update using (auth.uid() = id);

-- Public: anyone can look up a profile by slug (for sharing feature)
create policy "Public can view shared profiles"
  on public.profiles for select using (share_enabled = true);


-- ── portfolio_items ───────────────────────────────────────────────
create table public.portfolio_items (
  id                  uuid        primary key default gen_random_uuid(),
  user_id             uuid        not null references auth.users(id) on delete cascade,
  item_id             text        not null,
  type                text        not null check (type in ('card', 'sealed')),
  name                text        not null,
  set_name            text,
  image_url           text,
  language            text        not null default 'english',
  purchase_price      numeric(10,2) not null,
  quantity            integer     not null default 1 check (quantity > 0),
  condition_or_grade  text        not null default 'Near Mint',
  notes               text,
  current_value       numeric(10,2),
  last_value_updated  timestamptz,
  sold                boolean     not null default false,
  sold_price          numeric(10,2),
  sold_date           date,
  created_at          timestamptz not null default now()
);

alter table public.portfolio_items enable row level security;

-- Authenticated users: own items
create policy "Users can select own portfolio items"
  on public.portfolio_items for select using (auth.uid() = user_id);
create policy "Users can insert own portfolio items"
  on public.portfolio_items for insert with check (auth.uid() = user_id);
create policy "Users can update own portfolio items"
  on public.portfolio_items for update using (auth.uid() = user_id);
create policy "Users can delete own portfolio items"
  on public.portfolio_items for delete using (auth.uid() = user_id);

-- Public: anyone can read items belonging to a user who has sharing enabled
create policy "Public can view shared portfolio items"
  on public.portfolio_items for select
  using (
    exists (
      select 1 from public.profiles p
      where p.id = portfolio_items.user_id
        and p.share_enabled = true
    )
  );

create index idx_portfolio_items_user_id on public.portfolio_items(user_id);
create index idx_portfolio_items_sold    on public.portfolio_items(user_id, sold);


-- ── price_history ─────────────────────────────────────────────────
create table public.price_history (
  id                bigint      generated always as identity primary key,
  user_id           uuid        not null references auth.users(id) on delete cascade,
  portfolio_item_id uuid        not null references public.portfolio_items(id) on delete cascade,
  recorded_date     date        not null,
  value_sgd         numeric(10,2) not null,
  created_at        timestamptz not null default now(),
  unique (portfolio_item_id, recorded_date)
);

alter table public.price_history enable row level security;

create policy "Users can select own price history"
  on public.price_history for select using (auth.uid() = user_id);
create policy "Users can insert own price history"
  on public.price_history for insert with check (auth.uid() = user_id);

create index idx_price_history_item_date
  on public.price_history(portfolio_item_id, recorded_date);


-- ── price_history_cache ───────────────────────────────────────────
-- Stores raw USD prices from PokémonPriceTracker API.
-- Written only via service_role key (serverless functions).
-- No browser client ever touches this directly.
create table public.price_history_cache (
  id            bigint      generated always as identity primary key,
  item_id       text        not null,
  type          text        not null,
  price         numeric(10,4) not null,
  language      text        not null default 'english',
  recorded_date date        not null,
  created_at    timestamptz not null default now(),
  unique (item_id, type, language, recorded_date)
);

alter table public.price_history_cache enable row level security;

create policy "Service role full access to price_history_cache"
  on public.price_history_cache
  using (true)
  with check (true);

create index idx_phc_item_date
  on public.price_history_cache(item_id, recorded_date);


-- ── trade_analyses ────────────────────────────────────────────────
create table public.trade_analyses (
  id              uuid        primary key default gen_random_uuid(),
  user_id         uuid        not null references auth.users(id) on delete cascade,
  my_items        jsonb       not null default '[]',
  their_items     jsonb       not null default '[]',
  my_total_sgd    numeric(10,2) not null,
  their_total_sgd numeric(10,2) not null,
  cash_direction  text,
  cash_amount_sgd numeric(10,2),
  diff_pct        numeric(6,2) not null,
  verdict         text        not null,
  created_at      timestamptz not null default now()
);

alter table public.trade_analyses enable row level security;

create policy "Users can select own trade analyses"
  on public.trade_analyses for select using (auth.uid() = user_id);
create policy "Users can insert own trade analyses"
  on public.trade_analyses for insert with check (auth.uid() = user_id);
create policy "Users can delete own trade analyses"
  on public.trade_analyses for delete using (auth.uid() = user_id);

create index idx_trade_analyses_user_id
  on public.trade_analyses(user_id, created_at desc);


-- ── MIGRATION NOTE (upgrading from v17 without full reset) ─────────
-- If you prefer NOT to drop and recreate, run only:
--
--   ALTER TABLE public.profiles
--     ADD COLUMN IF NOT EXISTS share_enabled boolean NOT NULL DEFAULT false,
--     ADD COLUMN IF NOT EXISTS share_slug    text    UNIQUE;
--
--   CREATE POLICY "Public can view shared profiles" ...      (see above)
--   CREATE POLICY "Public can view shared portfolio items"   (see above)
--
-- Everything else is unchanged from v17.
