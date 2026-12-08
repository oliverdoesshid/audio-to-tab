-- Public community sheets for the free sideload build.
--
-- This is the schema applied to the project referenced by
-- Config/AudioToTab-Info.plist and project.yml. It is intentionally not a
-- general-purpose community service: rows are immutable, anonymous inserts are
-- allowed, and there is no update or delete policy.

create table if not exists public.community_tabs (
  id uuid primary key default gen_random_uuid(),
  title text not null check (char_length(title) between 1 and 80),
  author text not null default 'Anonymous' check (char_length(author) <= 40),
  tab_text text not null check (octet_length(tab_text) <= 64000),
  created_at timestamptz not null default now(),
  capo integer not null default 0 check (capo between 0 and 12),
  transpose integer not null default 0 check (transpose between 0 and 12),
  max_fret integer not null default 19 check (max_fret between 12 and 24),
  voice text not null default 'fullMix' check (voice in ('fullMix', 'melody')),
  note_count integer not null default 1 check (note_count > 0),
  schema_version integer not null default 2 check (schema_version = 2)
);

create index if not exists community_tabs_created_at_idx
  on public.community_tabs (created_at desc);

alter table public.community_tabs enable row level security;

grant usage on schema public to anon;
grant select, insert on public.community_tabs to anon;

drop policy if exists "Public read" on public.community_tabs;
create policy "Public read"
  on public.community_tabs
  for select
  to anon
  using (true);

drop policy if exists "Public insert" on public.community_tabs;
create policy "Public insert"
  on public.community_tabs
  for insert
  to anon
  with check (
    char_length(title) between 1 and 80
    and char_length(author) <= 40
    and octet_length(tab_text) <= 64000
    and capo between 0 and 12
    and transpose between 0 and 12
    and max_fret between 12 and 24
    and voice in ('fullMix', 'melody')
    and note_count > 0
    and schema_version = 2
  );
