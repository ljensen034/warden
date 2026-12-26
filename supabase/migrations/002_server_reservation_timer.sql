-- Warden: start and expire reservations on the server, every minute,
-- even when nobody has the app open.
-- Run once in Supabase → SQL Editor. Safe to run again.
--
-- Before running: Supabase → Database → Extensions → enable "pg_cron".
-- (The first line below also tries to enable it.)
--
-- What it does, matching what the app did in the browser:
--   * A reservation that has started puts an Available channel to Reserved.
--   * On the next run, a channel Reserved for that reservation goes to In Use.
--   * When a reservation ends, one "Expired" entry is written to the
--     activity log per channel (once only).
-- Open copies of the app see the job's heartbeat in warden_server_jobs
-- and stop doing this work themselves.

create extension if not exists pg_cron;

create table if not exists public.warden_server_jobs (
  name     text primary key,
  last_run timestamptz not null default now()
);
alter table public.warden_server_jobs enable row level security;
drop policy if exists "signed-in users can read job heartbeats" on public.warden_server_jobs;
create policy "signed-in users can read job heartbeats"
  on public.warden_server_jobs for select to authenticated using (true);

-- Remembers which reservations already got their "Expired" log entry.
create table if not exists public.reservation_expiry_log (
  reservation_id text primary key,
  logged_at      timestamptz not null default now()
);
alter table public.reservation_expiry_log enable row level security;

create or replace function public.warden_log(
  p_action text, p_detail text, p_agency jsonb
) returns void
language plpgsql security definer set search_path = public as $$
begin
  -- jsonb_populate_record converts agency_id to whatever type the
  -- activity_log column uses, so this works for integer or uuid ids.
  insert into activity_log (message, category, action, detail, actor, actor_role, agency_id)
  select '[RESERVATION] ' || p_action || ' — ' || p_detail, 'reservation', p_action, p_detail,
         'Schedule', 'system', rec.agency_id
  from jsonb_populate_record(null::activity_log, jsonb_build_object('agency_id', p_agency)) rec;
end $$;

create or replace function public.warden_apply_scheduled_reservations()
returns void
language plpgsql security definer set search_path = public as $$
declare
  r   record;
  rj  jsonb;
  ch  record;
  cj  jsonb;
  ids text[];
  n   int;
begin
  for r in
    select * from reservations
    where "start" <= now() and end_time > now() - interval '5 minutes'
  loop
    rj := to_jsonb(r);
    ids := array(
      select jsonb_array_elements_text(
        case when jsonb_typeof(rj->'channel_ids') = 'array' then rj->'channel_ids' else '[]'::jsonb end)
      union
      select rj->>'channel_id' where coalesce(rj->>'channel_id', '') <> ''
    );

    for ch in select * from channels where id::text = any(ids) loop
      cj := to_jsonb(ch);

      if r.end_time > now() then
        -- Window underway.
        if ch.status = 'available' then
          update channels
             set status = 'reserved', active_for = r.title,
                 agency = coalesce(nullif(rj->>'agency', ''), ch.agency),
                 updated_by = 'Schedule', updated_at = now()
           where id = ch.id and status = 'available';
          get diagnostics n = row_count;
          if n > 0 then
            perform warden_log('Activated',
              format('"%s" started — %s set to Reserved', r.title, ch.designator),
              coalesce(cj->'agency_id', rj->'agency_id'));
          end if;
        elsif ch.status = 'reserved' and coalesce(ch.active_for, '') in ('', r.title) then
          update channels
             set status = 'active', active_for = r.title,
                 agency = coalesce(nullif(rj->>'agency', ''), ch.agency),
                 updated_by = 'Schedule', updated_at = now()
           where id = ch.id and status = 'reserved';
          get diagnostics n = row_count;
          if n > 0 then
            perform warden_log('In Use',
              format('"%s" is now underway — %s set to In Use', r.title, ch.designator),
              coalesce(cj->'agency_id', rj->'agency_id'));
          end if;
        end if;
      end if;
    end loop;

    -- Window just ended: log once per reservation (one line per channel).
    if r.end_time <= now() then
      insert into reservation_expiry_log (reservation_id) values (r.id::text)
      on conflict do nothing;
      get diagnostics n = row_count;
      if n > 0 then
        for ch in select * from channels where id::text = any(ids) loop
          perform warden_log('Expired',
            format('"%s" window ended — %s may need release', r.title, ch.designator),
            coalesce(to_jsonb(ch)->'agency_id', rj->'agency_id'));
        end loop;
      end if;
    end if;
  end loop;

  -- Keep the expiry memory small.
  delete from reservation_expiry_log where logged_at < now() - interval '30 days';

  insert into warden_server_jobs (name, last_run) values ('reservations', now())
  on conflict (name) do update set last_run = excluded.last_run;
end $$;

revoke all on function public.warden_apply_scheduled_reservations() from public, anon, authenticated;
revoke all on function public.warden_log(text, text, jsonb) from public, anon, authenticated;

-- Every minute. Re-running this file replaces the old schedule.
select cron.unschedule('warden-reservations')
where exists (select 1 from cron.job where jobname = 'warden-reservations');
select cron.schedule('warden-reservations', '* * * * *',
  $$select public.warden_apply_scheduled_reservations()$$);
