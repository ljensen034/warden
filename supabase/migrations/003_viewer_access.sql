-- Warden: shared viewer login that works on every device, and database
-- rules that keep viewer accounts read-only.
-- Run once in Supabase → SQL Editor. Safe to run again.
--
-- 1. The viewer account's email and password move from each admin's
--    browser into this table. Nobody can read the table directly: the
--    "Continue as Viewer" button gets them through get_viewer_login(),
--    and only admins can change them through set_viewer_login().
-- 2. Every table that already has row-level security gets an extra
--    "restrictive" rule: accounts whose profile role is 'viewer' can't
--    insert, update or delete. Restrictive rules can only take access
--    away from viewers; they never add access or affect anyone else.
--    (Viewers can still add their own entries to activity_log and
--    inventory_log, so their sign-ins and views stay on record.)

-- ── Who is who ──
create or replace function public.warden_is_viewer()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select role = 'viewer' from profiles where id = auth.uid()), false)
$$;

create or replace function public.warden_is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((
    select role = 'admin' or coalesce((to_jsonb(p)->>'super_admin')::boolean, false)
                          or coalesce((to_jsonb(p)->>'can_admin')::boolean, false)
    from profiles p where p.id = auth.uid()), false)
$$;

-- ── Shared viewer login ──
create table if not exists public.viewer_login (
  id         int primary key default 1 check (id = 1),
  email      text not null,
  password   text not null,
  updated_by text,
  updated_at timestamptz not null default now()
);
alter table public.viewer_login enable row level security;
-- No policies on purpose: only the functions below can touch it.

create or replace function public.get_viewer_login()
returns table (email text, password text)
language sql stable security definer set search_path = public as $$
  select email, password from viewer_login where id = 1
$$;

create or replace function public.viewer_login_configured()
returns table (email text, updated_at timestamptz)
language sql stable security definer set search_path = public as $$
  select email, updated_at from viewer_login where id = 1 and warden_is_admin()
$$;

create or replace function public.set_viewer_login(p_email text, p_password text)
returns void language plpgsql security definer set search_path = public as $$
declare v_role text;
begin
  if not warden_is_admin() then raise exception 'Only admins can change the viewer login'; end if;
  if coalesce(p_email, '') = '' or coalesce(p_password, '') = '' then
    raise exception 'Email and password are both required';
  end if;
  select p.role into v_role from profiles p join auth.users u on u.id = p.id
   where lower(u.email) = lower(p_email);
  if v_role is distinct from 'viewer' then
    raise exception 'That account''s profile role must be "viewer" (it is %)', coalesce(v_role, 'missing');
  end if;
  insert into viewer_login (id, email, password, updated_by, updated_at)
  values (1, p_email, p_password, (select name from profiles where id = auth.uid()), now())
  on conflict (id) do update set email = excluded.email, password = excluded.password,
    updated_by = excluded.updated_by, updated_at = excluded.updated_at;
end $$;

create or replace function public.clear_viewer_login()
returns void language plpgsql security definer set search_path = public as $$
begin
  if not warden_is_admin() then raise exception 'Only admins can change the viewer login'; end if;
  delete from viewer_login where id = 1;
end $$;

revoke all on function public.set_viewer_login(text, text) from public, anon;
revoke all on function public.clear_viewer_login() from public, anon;
revoke all on function public.viewer_login_configured() from public, anon;
grant execute on function public.get_viewer_login() to anon, authenticated;
grant execute on function public.set_viewer_login(text, text) to authenticated;
grant execute on function public.clear_viewer_login() to authenticated;
grant execute on function public.viewer_login_configured() to authenticated;

-- ── Viewers are read-only ──
do $$
declare t record;
begin
  for t in
    select c.relname as tablename
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind = 'r' and c.relrowsecurity
      and c.relname not in ('viewer_login', 'reservation_expiry_log', 'warden_server_jobs')
  loop
    execute format('drop policy if exists warden_viewer_no_insert on public.%I', t.tablename);
    execute format('drop policy if exists warden_viewer_no_update on public.%I', t.tablename);
    execute format('drop policy if exists warden_viewer_no_delete on public.%I', t.tablename);
    if t.tablename not in ('activity_log', 'inventory_log') then
      execute format('create policy warden_viewer_no_insert on public.%I as restrictive for insert to authenticated with check (not public.warden_is_viewer())', t.tablename);
    end if;
    execute format('create policy warden_viewer_no_update on public.%I as restrictive for update to authenticated using (not public.warden_is_viewer()) with check (not public.warden_is_viewer())', t.tablename);
    execute format('create policy warden_viewer_no_delete on public.%I as restrictive for delete to authenticated using (not public.warden_is_viewer())', t.tablename);
  end loop;
end $$;

-- Tables WITHOUT row-level security are open to anyone with the public
-- key, and the rule above can't protect them. This lists them so they
-- can be reviewed (it changes nothing).
select c.relname as "tables without row-level security"
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity
order by 1;
