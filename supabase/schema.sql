-- AMR Jobs (Anders Mertz Rimmen): jobs, purchases, receipts and reminders.
-- Lives in the shared Krarim project (rdabjsryzearizqbafpu) beside Krarim, Kririm, The Rimmens, N Training and Rimbak.
-- Adds only amr_* tables, one function and one private storage bucket; touches nothing the other sites use.
-- Access: only accounts listed in amr_members (Anders' Rimbak login) can read or write anything.

begin;

do $$ begin
  if not exists (select 1 from auth.users where email = 'anders@familiekalender.example') then
    raise exception 'Anders'' login anders@familiekalender.example not found; nothing created';
  end if;
end $$;

create table public.amr_members (
  user_id uuid primary key references auth.users(id) on delete cascade
);

create or replace function public.amr_is_member() returns boolean
  language sql stable security definer set search_path = public
as $$ select exists (select 1 from public.amr_members where user_id = auth.uid()) $$;
revoke all on function public.amr_is_member() from public, anon;
grant execute on function public.amr_is_member() to authenticated;

create table public.amr_jobs (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) between 1 and 60),
  color text not null check (color ~ '^#[0-9a-fA-F]{6}$'),
  sort int not null default 0,
  created_at timestamptz not null default now()
);

create table public.amr_entries (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null references public.amr_jobs(id) on delete cascade,
  kind text not null check (kind in ('kvittering', 'koeb', 'husk')),
  day date,
  title text not null default '' check (length(title) <= 300),
  amount numeric(12,2),
  done boolean not null default false,
  photo text check (photo is null or photo ~ '^[0-9a-f-]{36}\.jpg$'),
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (kind = 'husk' or day is not null)
);
create index amr_entries_job_idx on public.amr_entries(job_id);
create index amr_entries_day_idx on public.amr_entries(day);

alter table public.amr_members enable row level security;
alter table public.amr_jobs enable row level security;
alter table public.amr_entries enable row level security;

revoke all on public.amr_members, public.amr_jobs, public.amr_entries from anon, authenticated;
grant select on public.amr_members to authenticated;
grant select, insert, update, delete on public.amr_jobs, public.amr_entries to authenticated;

create policy "amr: see own membership" on public.amr_members
  for select to authenticated using (user_id = auth.uid());
create policy "amr: members use jobs" on public.amr_jobs
  for all to authenticated using (public.amr_is_member()) with check (public.amr_is_member());
create policy "amr: members use entries" on public.amr_entries
  for all to authenticated using (public.amr_is_member()) with check (public.amr_is_member());

-- private bucket for receipt photos (max 10 MB, images only)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('amr-kvitteringer', 'amr-kvitteringer', false, 10485760, array['image/jpeg', 'image/png', 'image/webp']);

create policy "amr: members read receipts" on storage.objects
  for select to authenticated using (bucket_id = 'amr-kvitteringer' and public.amr_is_member());
create policy "amr: members add receipts" on storage.objects
  for insert to authenticated with check (bucket_id = 'amr-kvitteringer' and public.amr_is_member());
create policy "amr: members change receipts" on storage.objects
  for update to authenticated using (bucket_id = 'amr-kvitteringer' and public.amr_is_member())
  with check (bucket_id = 'amr-kvitteringer' and public.amr_is_member());
create policy "amr: members delete receipts" on storage.objects
  for delete to authenticated using (bucket_id = 'amr-kvitteringer' and public.amr_is_member());

-- Anders (his Rimbak login) is the only member
insert into public.amr_members (user_id)
select id from auth.users where email = 'anders@familiekalender.example';

-- the seven jobs; names are placeholders he renames in the app
insert into public.amr_jobs (name, color, sort) values
  ('Kaffebaren', '#e5484d', 0),
  ('Job 2', '#f76b15', 1),
  ('Job 3', '#30a46c', 2),
  ('Job 4', '#0090ff', 3),
  ('Job 5', '#8e4ec6', 4),
  ('Job 6', '#d6409f', 5),
  ('Job 7', '#a0705a', 6);

commit;
