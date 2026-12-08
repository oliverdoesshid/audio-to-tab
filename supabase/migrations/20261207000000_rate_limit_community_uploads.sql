-- Server-side upload throttle for the free community feed.
--
-- Anonymous clients can reach public.community_tabs directly through the Data
-- API, so the limit has to live in Postgres. This per-row trigger records each
-- accepted row and rejects the next row once a client or the whole table has
-- used its allowance. Counting rows, not HTTP requests, also stops a single
-- bulk JSON insert from adding many rows under one request.
--
-- The trigger needs no PostgREST configuration and no secret in the app. The
-- only client credential remains the publishable key.

create schema if not exists private;

create table if not exists private.community_upload_attempts (
  id bigint generated always as identity primary key,
  ip inet not null,
  created_at timestamptz not null default now()
);

create index if not exists community_upload_attempts_ip_time_idx
  on private.community_upload_attempts (ip, created_at desc);

create index if not exists community_upload_attempts_time_idx
  on private.community_upload_attempts (created_at desc);

alter table private.community_upload_attempts enable row level security;

-- The trigger runs as its owner and writes this table. No client role needs
-- direct access, and the private schema is not exposed through the Data API.
revoke all on table private.community_upload_attempts
  from anon, authenticated, service_role, public;

create or replace function private.enforce_community_upload_limit()
returns trigger
language plpgsql
security definer
set search_path = private, pg_temp
as $$
declare
  -- Tune these values, then re-run this function definition.
  max_per_ip_window constant integer := 5;    -- rows per IP per 10 minutes
  max_per_ip_day    constant integer := 25;   -- rows per IP per day
  max_global_hour   constant integer := 100;  -- rows across all clients per hour

  req_method  text := nullif(current_setting('request.method', true), '');
  req_headers json;
  req_ip      inet;
  ip_window   integer;
  ip_day      integer;
  global_hour integer;
begin
  -- Direct SQL (the dashboard table editor, migrations, owner moderation) has
  -- no request.method. Only Data API inserts are throttled.
  if req_method is null then
    return new;
  end if;

  begin
    req_headers := coalesce(
      nullif(current_setting('request.headers', true), '')::json,
      '{}'::json
    );
    req_ip := coalesce(
      nullif(btrim(req_headers->>'cf-connecting-ip'), ''),
      nullif(btrim(split_part(req_headers->>'x-forwarded-for', ',', 1)), ''),
      '0.0.0.0'
    )::inet;
  exception when others then
    -- A malformed or missing forwarding header shares one conservative bucket.
    req_ip := '0.0.0.0';
  end;

  -- The trigger and the insert it guards run in one transaction. The lock makes
  -- the count-and-record step atomic, and the row count includes earlier rows
  -- of a multi-row insert in the same transaction.
  perform pg_advisory_xact_lock(
    hashtextextended('community_upload_rate_limit', 0)
  );

  delete from private.community_upload_attempts
  where created_at < now() - interval '2 days';

  select count(*) into ip_window
  from private.community_upload_attempts
  where ip = req_ip and created_at > now() - interval '10 minutes';

  select count(*) into ip_day
  from private.community_upload_attempts
  where ip = req_ip and created_at > now() - interval '1 day';

  select count(*) into global_hour
  from private.community_upload_attempts
  where created_at > now() - interval '1 hour';

  if ip_window >= max_per_ip_window
     or ip_day >= max_per_ip_day
     or global_hour >= max_global_hour then
    -- PostgREST requires both `code` and `message` in this JSON payload; a
    -- payload without `code` is rejected as PGRST121 / HTTP 500.
    raise sqlstate 'PGRST' using
      message = json_build_object(
        'code', '429',
        'message', 'Too many community uploads. Try again later.'
      )::text,
      detail = json_build_object(
        'status', 429,
        'status_text', 'Too Many Requests',
        'headers', json_build_object('Retry-After', '600')
      )::text;
  end if;

  insert into private.community_upload_attempts (ip) values (req_ip);
  return new;
end;
$$;

revoke all on function private.enforce_community_upload_limit() from public;

drop trigger if exists community_tabs_upload_limit on public.community_tabs;
create trigger community_tabs_upload_limit
  before insert on public.community_tabs
  for each row
  execute function private.enforce_community_upload_limit();
