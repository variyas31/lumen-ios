-- 0001 Foundation: extensions, schemas, enums, reference data tables, helpers.
-- Target: Supabase Postgres 15+/17. Local test harness: plain Postgres 16 + supabase/tests/_shim.sql.

create extension if not exists pgcrypto;
create extension if not exists pg_trgm;
create extension if not exists unaccent;

-- `public`   : exposed through PostgREST. Only content safe for clients + user-owned rows (with RLS).
-- `editorial`: newsroom internals (raw articles, licences, review queue). Never exposed to the API.
-- `ops`      : audit log, staff roles, job runs. Never exposed to the API.
create schema if not exists editorial;
create schema if not exists ops;

revoke all on schema editorial from public;
revoke all on schema ops from public;

-- ---------------------------------------------------------------- enums
create type public.story_status    as enum ('draft', 'in_review', 'published', 'archived', 'retracted');
create type public.summary_mode    as enum ('ultra', 'standard', 'detailed', 'bullets', 'simple');
create type public.claim_kind      as enum ('confirmed', 'allegation', 'developing', 'opinion', 'prediction', 'analysis', 'unverified');
create type public.correction_kind as enum ('correction', 'clarification', 'update', 'retraction');
create type public.follow_target   as enum ('story', 'topic', 'publisher', 'entity', 'country');
create type public.entity_kind     as enum ('person', 'organization', 'place', 'event', 'product', 'other');

create type editorial.feed_kind      as enum ('rss', 'atom', 'json_feed', 'partner_api', 'sitemap_news');
create type editorial.licence_basis  as enum ('partner_contract', 'syndication_contract', 'published_feed_terms',
                                              'government_open_licence', 'creative_commons', 'public_domain', 'dev_fixture');
create type editorial.article_state  as enum ('active', 'updated', 'corrected', 'retracted', 'removed_by_publisher', 'suppressed');
create type editorial.review_reason  as enum ('sensitive_topic', 'low_grounding', 'contradiction', 'high_impact',
                                              'breaking_unconfirmed', 'user_report', 'publisher_correction', 'manual');
create type editorial.review_state   as enum ('open', 'in_progress', 'approved', 'rejected', 'escalated');
create type editorial.validation_state as enum ('pending', 'passed', 'failed', 'needs_human');

create type ops.staff_role as enum ('admin', 'editor', 'support', 'analyst');

-- ---------------------------------------------------------------- helpers
create or replace function public.touch_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

-- ---------------------------------------------------------------- reference data
create table public.languages (
  code            text primary key check (code ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),  -- BCP 47
  english_name    text not null,
  native_name     text not null,
  is_rtl          boolean not null default false,
  ui_enabled      boolean not null default false,   -- app UI localised
  news_enabled    boolean not null default false,   -- we ingest / translate news in it
  rollout_stage   text not null default 'planned' check (rollout_stage in ('planned', 'beta', 'ga'))
);

create table public.regions (
  code   text primary key,           -- e.g. 'europe', 'south_asia', 'oceania'
  name   text not null
);

create table public.countries (
  code             char(2) primary key check (code ~ '^[A-Z]{2}$'),   -- ISO 3166-1 alpha-2
  name             text not null,
  region_code      text not null references public.regions(code),
  default_language text not null references public.languages(code),
  edition_enabled  boolean not null default false,
  launch_wave      smallint                                     -- 1 = initial markets
);

create table public.topics (
  slug        text primary key check (slug ~ '^[a-z0-9_]+$'),
  parent_slug text references public.topics(slug),
  names       jsonb not null default '{}'::jsonb,     -- {"en":"Technology","hi":"प्रौद्योगिकी"}
  is_sensitive boolean not null default false,        -- health/religion/politics etc: never used for ad targeting
  sort_order  smallint not null default 100
);
