-- Warden: phone/desktop push alerts and a calendar feed for reservations.
-- Run once in Supabase → SQL Editor, AFTER 001–003. Safe to run again.
-- Also needs the two Edge Functions in supabase/functions/ (send-push,
-- calendar); see SETUP-STEPS.md.

create extension if not exists pg_net;
create extension if not exists pgcrypto;

-- ── Keys and settings (no direct access; functions only) ──
create table if not exists public.push_keys (
  id           int primary key default 1 check (id = 1),
  public_key   text,             -- VAPID public key (base64url), made in Admin → System
  private_key  text,             -- VAPID private key (base64url); only the Edge Function reads it
  hook_secret  text not null default encode(gen_random_bytes(24), 'hex'),
  function_url text not null default 'https://zjnhwmkkjgogtyidzrjm.supabase.co/functions/v1/send-push'
);
alter table public.push_keys enable row level security;
insert into public.push_keys (id) values (1) on conflict do nothing;

create or replace function public.get_push_public_key()
returns text language sql stable security definer set search_path = public as $$
  select public_key from push_keys where id = 1
$$;

create or replace function public.set_push_keys(p_public text, p_private text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not warden_is_admin() then raise exception 'Only admins can set up alerts'; end if;
  update push_keys set public_key = p_public, private_key = p_private where id = 1;
  -- Subscriptions made with old keys can't be used any more.
  delete from push_subscriptions;
end $$;

-- ── Who wants which alerts ──
create table if not exists public.push_subscriptions (
  endpoint   text primary key,
  p256dh     text not null,
  auth       text not null,
  user_id    uuid not null default auth.uid(),
  agency_id  text,                -- kept as text so it works with integer or uuid agency ids
  topics     text[] not null default array['status','requests','overdue','lost'],
  created_at timestamptz not null default now()
);
alter table public.push_subscriptions enable row level security;
drop policy if exists "own push subscriptions" on public.push_subscriptions;
create policy "own push subscriptions" on public.push_subscriptions
  for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

revoke all on function public.set_push_keys(text, text) from public, anon;
grant execute on function public.set_push_keys(text, text) to authenticated;
grant execute on function public.get_push_public_key() to authenticated;

-- ── Sending: hand the alert to the send-push Edge Function ──
create or replace function public.warden_queue_push(p_agency text, p_topic text, p_title text, p_body text)
returns void language plpgsql security definer set search_path = public as $$
declare k push_keys;
begin
  select * into k from push_keys where id = 1;
  if k.public_key is null or k.private_key is null then return; end if;   -- alerts not set up yet
  if not exists (select 1 from push_subscriptions where p_topic = any(topics)) then return; end if;
  perform net.http_post(
    url := k.function_url,
    body := jsonb_build_object('agency_id', p_agency, 'topic', p_topic, 'title', p_title, 'body', p_body),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-warden-hook', k.hook_secret)
  );
exception when others then
  raise warning 'warden_queue_push: %', sqlerrm;   -- never block the change that caused the alert
end $$;
revoke all on function public.warden_queue_push(text, text, text, text) from public, anon, authenticated;

-- Channel status changes
create or replace function public.warden_push_channel_status() returns trigger
language plpgsql security definer set search_path = public as $$
declare label text;
begin
  if new.status is distinct from old.status then
    label := case new.status when 'active' then 'In Use' when 'reserved' then 'Reserved'
                             when 'available' then 'Available' else initcap(coalesce(new.status, '')) end;
    perform warden_queue_push(to_jsonb(new)->>'agency_id', 'status',
      coalesce(new.designator, 'Channel') || ' → ' || label,
      coalesce(nullif(new.active_for, ''), 'Status changed') || coalesce(' · ' || nullif(new.updated_by, ''), ''));
  end if;
  return new;
end $$;
drop trigger if exists warden_push_channel_status on public.channels;
create trigger warden_push_channel_status after update of status on public.channels
  for each row execute function public.warden_push_channel_status();

-- New comm plan requests
create or replace function public.warden_push_new_request() returns trigger
language plpgsql security definer set search_path = public as $$
declare j jsonb := to_jsonb(new);
begin
  perform warden_queue_push(j->>'agency_id', 'requests', 'New comm plan request',
    coalesce(j->>'incident_name', j->>'event_name', j->>'title', j->>'requestor_name', j->>'requestor', 'A new request came in'));
  return new;
end $$;
drop trigger if exists warden_push_new_request on public.comm_plan_requests;
create trigger warden_push_new_request after insert on public.comm_plan_requests
  for each row execute function public.warden_push_new_request();

-- Radios marked lost or stolen
create or replace function public.warden_push_radio_lost() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status in ('lost', 'stolen') and old.status is distinct from new.status then
    perform warden_queue_push(to_jsonb(new)->>'agency_id', 'lost',
      'Radio ' || coalesce(new.serial_number, '') || ' marked ' || upper(new.status),
      coalesce('Last with ' || nullif(new.assigned_unit, ''), 'Check Radio Inventory'));
  end if;
  return new;
end $$;
drop trigger if exists warden_push_radio_lost on public.radio_inventory;
create trigger warden_push_radio_lost after update of status on public.radio_inventory
  for each row execute function public.warden_push_radio_lost();

-- Radios past their due-back time (needs 001), checked every 5 minutes
create table if not exists public.radio_overdue_alerts (
  radio_id text not null,
  due_back timestamptz not null,
  primary key (radio_id, due_back)
);
alter table public.radio_overdue_alerts enable row level security;

create or replace function public.warden_check_overdue_radios()
returns void language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in
    select * from radio_inventory
    where due_back is not null and due_back < now() and status in ('signed-out', 'assigned')
  loop
    insert into radio_overdue_alerts (radio_id, due_back) values (r.id::text, r.due_back)
    on conflict do nothing;
    if found then
      perform warden_queue_push(to_jsonb(r)->>'agency_id', 'overdue',
        'Radio ' || coalesce(r.serial_number, '') || ' is overdue',
        coalesce(nullif(r.assigned_unit, ''), 'Someone') || ' was due back ' ||
          to_char(r.due_back at time zone 'America/Los_Angeles', 'Mon DD HH12:MI AM'));
    end if;
  end loop;
  delete from radio_overdue_alerts where due_back < now() - interval '60 days';
end $$;
revoke all on function public.warden_check_overdue_radios() from public, anon, authenticated;

select cron.unschedule('warden-overdue-radios')
where exists (select 1 from cron.job where jobname = 'warden-overdue-radios');
select cron.schedule('warden-overdue-radios', '*/5 * * * *',
  $$select public.warden_check_overdue_radios()$$);

-- ── Calendar feed ──
-- One secret link per agency. Anyone with the link can read that
-- agency's reservation times and titles, so it can be reset.
create table if not exists public.calendar_feeds (
  agency_id  text primary key,
  token      text not null unique default encode(gen_random_bytes(18), 'hex'),
  created_at timestamptz not null default now()
);
alter table public.calendar_feeds enable row level security;

create or replace function public.get_calendar_feed_token(p_agency text, p_reset boolean default false)
returns text language plpgsql security definer set search_path = public as $$
declare t text;
begin
  if warden_is_viewer() then raise exception 'Viewers cannot create calendar links'; end if;
  if p_reset then delete from calendar_feeds where agency_id = coalesce(p_agency, ''); end if;
  insert into calendar_feeds (agency_id) values (coalesce(p_agency, '')) on conflict do nothing;
  select token into t from calendar_feeds where agency_id = coalesce(p_agency, '');
  return t;
end $$;
revoke all on function public.get_calendar_feed_token(text, boolean) from public, anon;
grant execute on function public.get_calendar_feed_token(text, boolean) to authenticated;
