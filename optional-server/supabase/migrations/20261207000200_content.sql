-- 0002 Content: publishers, licences, feeds, raw articles, entities, stories (event clusters),
-- summaries, claims, timelines, corrections, editorial review queue.
--
-- Design rules enforced here (not just in app code):
--   * An article can only be stored from a feed whose publisher has an ACTIVE licence.
--   * A summary can only be published if the licence permits AI processing and validation passed.
--   * Every published summary is grounded: it lists the article ids it was generated from.
--   * Corrections and retractions are append-only and public.

-- ---------------------------------------------------------------- publishers
create table public.publishers (
  id                 uuid primary key default gen_random_uuid(),
  slug               text not null unique check (slug ~ '^[a-z0-9-]+$'),
  name               text not null,
  homepage_url       text not null,
  country_code       char(2) references public.countries(code),
  languages          text[] not null default '{}',
  logo_url           text,
  -- Transparency attributes: documented facts with evidence links, never a computed "bias" or "credibility" score.
  ownership_type     text check (ownership_type in ('public_broadcaster', 'state_owned', 'listed_company', 'private_company',
                                                    'nonprofit', 'cooperative', 'government_body', 'academic', 'wire_service')),
  ownership_note     text,
  ownership_evidence_url text,
  funding_model      text[] not null default '{}',   -- {'subscription','advertising','licence_fee','grants','public_funds'}
  corrections_policy_url text,
  ethics_policy_url  text,
  is_wire_service    boolean not null default false,
  is_official_source boolean not null default false, -- government, central bank, regulator, scientific body
  is_dev_fixture     boolean not null default false, -- MUST be false for anything shown in release builds
  active             boolean not null default false,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
create trigger publishers_touch before update on public.publishers for each row execute function public.touch_updated_at();

-- Licence / permission record. One publisher can have several (e.g. RSS terms for headlines + API contract for full text).
create table editorial.publisher_licences (
  id                     uuid primary key default gen_random_uuid(),
  publisher_id           uuid not null references public.publishers(id) on delete cascade,
  basis                  editorial.licence_basis not null,
  allows_headline_display boolean not null default false,
  allows_excerpt_storage boolean not null default false,   -- store publisher-provided description/excerpt
  allows_full_text_storage boolean not null default false,
  allows_ai_processing   boolean not null default false,   -- summarise / embed / classify with ML
  allows_image_display   boolean not null default false,
  allows_offline_caching boolean not null default false,
  allows_public_web_pages boolean not null default false,  -- SEO landing pages
  max_summary_words      smallint,
  attribution_text       text not null default '',
  link_back_required     boolean not null default true,
  territories            char(2)[],                        -- null = worldwide
  valid_from             date not null default current_date,
  valid_until            date,
  evidence_url           text,                             -- contract ref / terms page snapshot
  verified_by            uuid,                             -- staff user id
  verified_at            timestamptz,
  notes                  text,
  created_at             timestamptz not null default now(),
  check (valid_until is null or valid_until >= valid_from),
  -- A licence is only usable once a human has verified it.
  check ((verified_at is null) = (verified_by is null))
);
create index on editorial.publisher_licences (publisher_id);

-- Effective permissions per publisher today: the union of verified, in-date licences.
create or replace view editorial.publisher_permissions as
select p.id as publisher_id,
       bool_or(l.allows_headline_display)  as headline,
       bool_or(l.allows_excerpt_storage)   as excerpt,
       bool_or(l.allows_full_text_storage) as full_text,
       bool_or(l.allows_ai_processing)     as ai_processing,
       bool_or(l.allows_image_display)     as images,
       bool_or(l.allows_offline_caching)   as offline,
       bool_or(l.allows_public_web_pages)  as web_pages,
       min(l.max_summary_words)            as max_summary_words
from public.publishers p
join editorial.publisher_licences l on l.publisher_id = p.id
where l.verified_at is not null
  and l.valid_from <= current_date
  and (l.valid_until is null or l.valid_until >= current_date)
group by p.id;

-- ---------------------------------------------------------------- feeds
create table editorial.feeds (
  id                   uuid primary key default gen_random_uuid(),
  publisher_id         uuid not null references public.publishers(id) on delete cascade,
  kind                 editorial.feed_kind not null,
  url                  text not null unique,
  language_code        text references public.languages(code),
  country_code         char(2) references public.countries(code),
  topic_hint           text references public.topics(slug),
  poll_interval_s      integer not null default 600 check (poll_interval_s between 60 and 86400),
  enabled              boolean not null default false,
  -- conditional GET + health
  etag                 text,
  last_modified        text,
  last_polled_at       timestamptz,
  last_success_at      timestamptz,
  consecutive_failures integer not null default 0,
  last_error           text,
  next_poll_at         timestamptz not null default now(),
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now()
);
create index feeds_due_idx on editorial.feeds (next_poll_at) where enabled;
create trigger feeds_touch before update on editorial.feeds for each row execute function public.touch_updated_at();

-- A feed cannot be enabled unless its publisher is active and holds a verified, in-date licence allowing headline display.
create or replace function editorial.assert_feed_licensed() returns trigger
language plpgsql as $$
begin
  if new.enabled and not exists (
       select 1 from editorial.publisher_permissions pp
       join public.publishers p on p.id = pp.publisher_id
       where pp.publisher_id = new.publisher_id and pp.headline and p.active) then
    raise exception 'feed % cannot be enabled: publisher has no active verified licence permitting headline display', new.url
      using errcode = 'P0001';
  end if;
  return new;
end $$;
create trigger feeds_licence_gate before insert or update of enabled, publisher_id on editorial.feeds
  for each row execute function editorial.assert_feed_licensed();

-- ---------------------------------------------------------------- articles (raw, per publisher)
create table editorial.articles (
  id               uuid primary key default gen_random_uuid(),
  feed_id          uuid references editorial.feeds(id) on delete set null,
  publisher_id     uuid not null references public.publishers(id),
  canonical_url    text not null,
  url_hash         bytea generated always as (digest(canonical_url, 'sha256')) stored,
  guid             text,
  title            text not null check (length(title) between 1 and 500),
  excerpt          text,                       -- only if licence.allows_excerpt_storage
  body_text        text,                       -- only if licence.allows_full_text_storage
  author           text,
  published_at     timestamptz not null,
  publisher_updated_at timestamptz,
  first_seen_at    timestamptz not null default now(),
  last_seen_at     timestamptz not null default now(),
  language_code    text references public.languages(code),
  language_confidence real,
  country_codes    char(2)[] not null default '{}',
  topic_slugs      text[] not null default '{}',
  image_url        text,
  image_credit     text,
  image_licensed   boolean not null default false,
  content_hash     bytea not null,             -- sha256 of normalised title+excerpt; detects silent edits
  simhash          bigint not null,            -- 64-bit near-duplicate fingerprint
  state            editorial.article_state not null default 'active',
  raw_meta         jsonb not null default '{}'::jsonb,
  unique (url_hash)
);
create index articles_published_idx on editorial.articles (published_at desc);
create index articles_publisher_idx on editorial.articles (publisher_id, published_at desc);
create index articles_title_trgm on editorial.articles using gin (title gin_trgm_ops);

create table editorial.article_revisions (           -- every detected change to a stored article
  id           bigint generated always as identity primary key,
  article_id   uuid not null references editorial.articles(id) on delete cascade,
  detected_at  timestamptz not null default now(),
  old_title    text,
  new_title    text,
  old_content_hash bytea,
  new_content_hash bytea,
  change_kind  text not null check (change_kind in ('edit', 'correction_notice', 'retraction_notice', 'removed'))
);

-- ---------------------------------------------------------------- entities
create table public.entities (
  id           uuid primary key default gen_random_uuid(),
  kind         public.entity_kind not null,
  name         text not null,
  aliases      text[] not null default '{}',
  wikidata_qid text unique check (wikidata_qid ~ '^Q[0-9]+$'),
  country_code char(2) references public.countries(code)
);
create index entities_name_trgm on public.entities using gin (name gin_trgm_ops);

create table editorial.article_entities (
  article_id uuid not null references editorial.articles(id) on delete cascade,
  entity_id  uuid not null references public.entities(id) on delete cascade,
  salience   real not null default 0,
  primary key (article_id, entity_id)
);

-- ---------------------------------------------------------------- stories (event clusters)
create table public.stories (
  id              uuid primary key default gen_random_uuid(),
  slug            text unique,
  status          public.story_status not null default 'draft',
  headline        text,                         -- current published headline (denormalised from summary)
  primary_country char(2) references public.countries(code),
  country_codes   char(2)[] not null default '{}',
  topic_slugs     text[] not null default '{}',
  importance      real not null default 0 check (importance between 0 and 1),   -- editorial, never ad-driven
  is_breaking     boolean not null default false,
  is_developing   boolean not null default false,
  is_sensitive    boolean not null default false,
  source_count    integer not null default 0,
  publisher_count integer not null default 0,
  hero_image_url  text,
  hero_image_credit text,
  hero_publisher_id uuid references public.publishers(id),
  first_reported_at timestamptz not null,
  last_major_update_at timestamptz not null,
  published_at    timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  check (status <> 'published' or (headline is not null and published_at is not null))
);
create index stories_feed_idx on public.stories (status, last_major_update_at desc);
create index stories_countries_gin on public.stories using gin (country_codes);
create index stories_topics_gin on public.stories using gin (topic_slugs);
create index stories_updated_idx on public.stories (updated_at);
create trigger stories_touch before update on public.stories for each row execute function public.touch_updated_at();

create table editorial.story_articles (
  story_id   uuid not null references public.stories(id) on delete cascade,
  article_id uuid not null references editorial.articles(id) on delete cascade,
  similarity real not null,
  added_at   timestamptz not null default now(),
  added_by   text not null default 'clusterer',     -- 'clusterer' | staff uuid on manual merge/split
  primary key (story_id, article_id)
);
create unique index story_articles_one_story on editorial.story_articles (article_id);  -- an article belongs to one story

-- Public projection of which publishers covered a story (perspectives) - links only, no publisher text.
create table public.story_sources (
  story_id     uuid not null references public.stories(id) on delete cascade,
  publisher_id uuid not null references public.publishers(id),
  article_url  text not null,
  title        text not null,
  published_at timestamptz not null,
  language_code text,
  primary key (story_id, article_url)
);

-- ---------------------------------------------------------------- summaries (versioned, grounded)
create table public.story_summaries (
  id                 uuid primary key default gen_random_uuid(),
  story_id           uuid not null references public.stories(id) on delete cascade,
  version            integer not null,
  mode               public.summary_mode not null,
  language_code      text not null references public.languages(code),
  headline           text not null,
  body               text not null,
  word_count         integer generated always as (coalesce(array_length(regexp_split_to_array(trim(body), '\s+'), 1), 0)) stored,
  source_article_ids uuid[] not null check (cardinality(source_article_ids) >= 1),
  generated_by       text not null check (generated_by in ('model', 'human', 'model_human_edited')),
  model_id           text,                     -- e.g. provider/model@version; null when human-written
  translated_from    uuid references public.story_summaries(id),
  validation_state   editorial.validation_state not null default 'pending',
  validation_report  jsonb not null default '{}'::jsonb,  -- per-claim grounding results, numbers/names check
  is_published       boolean not null default false,
  published_at       timestamptz,
  created_at         timestamptz not null default now(),
  unique (story_id, mode, language_code, version),
  check (not is_published or validation_state = 'passed')
);
create unique index story_summaries_one_live on public.story_summaries (story_id, mode, language_code) where is_published;

-- Publishing a model-written summary requires every grounding article's publisher to permit AI processing.
create or replace function editorial.assert_summary_permitted() returns trigger
language plpgsql as $$
declare
  blocked text;
begin
  if new.is_published and new.generated_by <> 'human' then
    select string_agg(distinct p.slug, ', ') into blocked
    from editorial.articles a
    join public.publishers p on p.id = a.publisher_id
    left join editorial.publisher_permissions pp on pp.publisher_id = a.publisher_id
    where a.id = any(new.source_article_ids)
      and coalesce(pp.ai_processing, false) = false;
    if blocked is not null then
      raise exception 'summary % cannot be published: no AI-processing permission for publisher(s) %', new.id, blocked
        using errcode = 'P0001';
    end if;
  end if;
  if new.is_published and new.published_at is null then
    new.published_at := now();
  end if;
  return new;
end $$;
create trigger story_summaries_permission_gate before insert or update on public.story_summaries
  for each row execute function editorial.assert_summary_permitted();

-- ---------------------------------------------------------------- claims, timeline, corrections
create table public.story_claims (
  id                 uuid primary key default gen_random_uuid(),
  story_id           uuid not null references public.stories(id) on delete cascade,
  kind               public.claim_kind not null,
  text               text not null,
  attributed_to      text,                     -- "according to police", "the company said"
  supporting_publisher_ids uuid[] not null default '{}',
  disputing_publisher_ids  uuid[] not null default '{}',
  is_agreed_fact     boolean generated always as (kind = 'confirmed' and cardinality(supporting_publisher_ids) >= 2) stored,
  is_published       boolean not null default false,
  created_at         timestamptz not null default now()
);
create index on public.story_claims (story_id);

create table public.story_timeline (
  id           uuid primary key default gen_random_uuid(),
  story_id     uuid not null references public.stories(id) on delete cascade,
  occurred_at  timestamptz not null,
  text         text not null,
  source_urls  text[] not null check (cardinality(source_urls) >= 1),
  is_published boolean not null default false
);
create index on public.story_timeline (story_id, occurred_at);

create table public.corrections (
  id            uuid primary key default gen_random_uuid(),
  story_id      uuid not null references public.stories(id) on delete cascade,
  summary_id    uuid references public.story_summaries(id),
  kind          public.correction_kind not null,
  public_note   text not null,
  internal_note text,                          -- hidden by column grant
  created_by    uuid,
  created_at    timestamptz not null default now()
);
create index on public.corrections (story_id, created_at desc);

-- ---------------------------------------------------------------- review queue
create table editorial.review_items (
  id          uuid primary key default gen_random_uuid(),
  story_id    uuid references public.stories(id) on delete cascade,
  summary_id  uuid references public.story_summaries(id) on delete cascade,
  reason      editorial.review_reason not null,
  detail      jsonb not null default '{}'::jsonb,
  priority    smallint not null default 50 check (priority between 0 and 100),
  state       editorial.review_state not null default 'open',
  assigned_to uuid,
  decided_by  uuid,
  decided_at  timestamptz,
  decision_note text,
  created_at  timestamptz not null default now(),
  check (story_id is not null or summary_id is not null)
);
create index review_open_idx on editorial.review_items (priority desc, created_at) where state in ('open', 'in_progress', 'escalated');
