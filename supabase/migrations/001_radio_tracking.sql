-- Warden: radio due-back, service and warranty tracking.
-- Run once in Supabase → SQL Editor. Safe to run again.
-- Until this runs, the app hides these fields and never sends them.

alter table public.radio_inventory
  add column if not exists due_back          timestamptz,
  add column if not exists next_service_date date,
  add column if not exists warranty_expires  date;

create index if not exists radio_inventory_due_back_idx
  on public.radio_inventory (due_back)
  where due_back is not null;
