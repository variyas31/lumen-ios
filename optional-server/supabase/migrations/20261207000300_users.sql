-- 0003 Users. Local-first: the app is fully usable as a guest with nothing stored here.
-- Rows are only written when the user signs in AND turns on sync for that data class.
-- Reading history and the interest profile are NOT stored server-side unless `sync_history` is on.

create table public.profiles (
  id              uuid primary key references auth.users(id) on delete cascade,
  display_name    text check (length(display_name) <= 80),
  app_language    text references public.languages(code),
  news_languages  text[] not null default '{}',
  country_codes   char(2)[] not null default '{}',
  sync_settings   boolean not null default false,
  sync_library    boolean not null default false,    -- bookmarks, collections, follows
  sync_history    boolean not null default false,    -- reading history (off by default)
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create trigger profiles_touch before update on public.profiles for each row execute function public.touch_updated_at();

create table public.user_settings (
  user_id     uuid primary key references public.profiles(id) on delete cascade,
  settings    jsonb not null default '{}'::jsonb,
  -- optimistic concurrency for multi-device sync: client sends the version it last saw
  version     bigint not null default 1,
  updated_at  timestamptz not null default now()
);

create table public.collections (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.profiles(id) on delete cascade,
  name        text not null check (length(name) between 1 and 80),
  icon        text,
  sort_order  integer not null default 0,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz,                           -- tombstone for sync
  unique (user_id, name)
);
create trigger collections_touch before update on public.collections for each row execute function public.touch_updated_at();

create table public.bookmarks (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references public.profiles(id) on delete cascade,
  story_id      uuid not null references public.stories(id) on delete cascade,
  collection_id uuid references public.collections(id) on delete set null,
  note          text check (length(note) <= 4000),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz,
  unique (user_id, story_id, collection_id)
);
create index on public.bookmarks (user_id, updated_at);
create trigger bookmarks_touch before update on public.bookmarks for each row execute function public.touch_updated_at();

create table public.follows (
  user_id     uuid not null references public.profiles(id) on delete cascade,
  target_type public.follow_target not null,
  target_key  text not null,              -- story uuid, topic slug, publisher uuid, entity uuid, ISO country
  notify      boolean not null default true,
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  primary key (user_id, target_type, target_key)
);
create index follows_target_idx on public.follows (target_type, target_key) where deleted_at is null;

create table public.reading_history (
  user_id     uuid not null references public.profiles(id) on delete cascade,
  story_id    uuid not null references public.stories(id) on delete cascade,
  first_read_at timestamptz not null default now(),
  dwell_ms    integer not null default 0 check (dwell_ms >= 0),
  primary key (user_id, story_id)
);

-- Guard: history rows are rejected unless the user opted in.
create or replace function public.assert_history_sync_enabled() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.profiles where id = new.user_id and sync_history) then
    raise exception 'reading history sync is disabled for this user' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger reading_history_opt_in before insert or update on public.reading_history
  for each row execute function public.assert_history_sync_enabled();

-- Subscription entitlements. Written ONLY by the RevenueCat webhook (service role). Clients read their own.
create table public.entitlements (
  user_id         uuid not null references public.profiles(id) on delete cascade,
  entitlement     text not null,                       -- 'premium'
  product_id      text,
  store           text check (store in ('app_store', 'play_store', 'promotional', 'stripe')),
  period_type     text check (period_type in ('normal', 'trial', 'intro', 'grace')),
  expires_at      timestamptz,
  will_renew      boolean,
  billing_issue_at timestamptz,
  last_event_id   text,                                -- idempotency for webhook replays
  updated_at      timestamptz not null default now(),
  primary key (user_id, entitlement)
);

create table public.push_tokens (
  token        text primary key,
  user_id      uuid references public.profiles(id) on delete cascade,  -- null = guest device
  installation_id uuid not null,                         -- random per install, not a device identifier
  environment  text not null check (environment in ('sandbox', 'production')),
  locale       text,
  timezone     text,
  quiet_hours  int4range,                                -- minutes from local midnight, e.g. [1320,420)
  created_at   timestamptz not null default now(),
  last_seen_at timestamptz not null default now()
);

create table public.user_reports (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid references public.profiles(id) on delete set null,
  story_id    uuid references public.stories(id) on delete cascade,
  summary_id  uuid references public.story_summaries(id) on delete cascade,
  kind        text not null check (kind in ('factual_error', 'misleading_headline', 'bad_translation', 'offensive', 'broken_link', 'ad_issue', 'other')),
  message     text check (length(message) <= 2000),
  created_at  timestamptz not null default now()
);

-- Create a profile automatically when an auth user is created (Apple / email / anonymous).
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id) values (new.id) on conflict do nothing;
  insert into public.user_settings (user_id) values (new.id) on conflict do nothing;
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();
