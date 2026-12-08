-- AMR Jobs, 2026-12-08: push notifications before a reminder's or a planned purchase's date.
-- Three new amr_* tables. The Edge Function amr-notify (supabase/functions/amr-notify) reads them with the service role;
-- pg_cron calls it every 15 minutes (see the end of this file). Touches nothing the other sites use.

begin;

-- one row per phone/browser that allows notifications
create table public.amr_push_subs (
  endpoint text primary key check (endpoint ~ '^https://' and length(endpoint) <= 1000),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  p256dh text not null check (length(p256dh) <= 200),
  auth text not null check (length(auth) <= 100),
  created_at timestamptz not null default now()
);

-- one row per user: when to be told
create table public.amr_notify_settings (
  user_id uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  enabled boolean not null default false,
  offsets int[] not null default '{1}' check (offsets <@ array[0, 1, 2, 3, 7, 14] and cardinality(offsets) between 1 and 6),
  at_time time not null default '07:30',
  kinds text[] not null default '{husk,koeb}' check (kinds <@ array['husk', 'koeb'] and cardinality(kinds) between 1 and 2),
  overdue boolean not null default false,
  updated_at timestamptz not null default now()
);

-- what has been sent, so nothing is sent twice (written only by the Edge Function)
create table public.amr_notify_sent (
  user_id uuid not null references auth.users(id) on delete cascade,
  key text not null,
  created_at timestamptz not null default now(),
  primary key (user_id, key)
);

alter table public.amr_push_subs enable row level security;
alter table public.amr_notify_settings enable row level security;
alter table public.amr_notify_sent enable row level security;

revoke all on public.amr_push_subs, public.amr_notify_settings, public.amr_notify_sent from anon, authenticated;
grant select, insert, update, delete on public.amr_push_subs, public.amr_notify_settings to authenticated;

create policy "amr: own push subscriptions" on public.amr_push_subs
  for all to authenticated
  using (user_id = auth.uid() and public.amr_is_member())
  with check (user_id = auth.uid() and public.amr_is_member());
create policy "amr: own notify settings" on public.amr_notify_settings
  for all to authenticated
  using (user_id = auth.uid() and public.amr_is_member())
  with check (user_id = auth.uid() and public.amr_is_member());
-- amr_notify_sent: no grants and no policies, so only the service role can use it

commit;

-- Schedule: run once, after the Edge Function amr-notify is deployed (JWT verification off).
-- The cron secret is generated inside the database and kept in Vault; it never leaves Postgres. The Edge Function
-- checks the header through amr_cron_ok(), which only the service role may call.
begin;
select vault.create_secret(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 'amr_cron_secret', 'AMR Jobs: pg_cron -> amr-notify');
create or replace function public.amr_cron_ok(s text) returns boolean
  language sql stable security definer set search_path = ''
as $$ select exists (select 1 from vault.decrypted_secrets where name = 'amr_cron_secret' and decrypted_secret = s) $$;
revoke all on function public.amr_cron_ok(text) from public, anon, authenticated;
grant execute on function public.amr_cron_ok(text) to service_role;
select cron.schedule('amr-notify', '*/15 * * * *', $cron$
  select net.http_post(
    url := 'https://rdabjsryzearizqbafpu.supabase.co/functions/v1/amr-notify',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'amr_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 20000);
$cron$);
commit;

-- The Edge Function reads with the service role; in this project new tables do not grant it anything by default.
grant select on public.amr_notify_settings, public.amr_jobs, public.amr_entries, public.amr_members to service_role;
grant select, delete on public.amr_push_subs to service_role;
grant select, insert, delete on public.amr_notify_sent to service_role;
