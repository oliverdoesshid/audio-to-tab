-- Bring the live table in line with the app's 0...12 upward transpose range.
--
-- The first migration allowed -12...12, but the app only supports raising the
-- arrangement (0...12) and its read path rejects anything outside that range.
-- Anonymous clients could otherwise insert a row the app would never show.
--
-- Safe to run after the create migration; the table is immutable apart from
-- owner moderation, so this only tightens validation.

alter table public.community_tabs
  drop constraint if exists community_tabs_transpose_check;

alter table public.community_tabs
  add constraint community_tabs_transpose_check
  check (transpose between 0 and 12);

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
