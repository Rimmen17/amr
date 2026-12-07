-- AMR Jobs, 2026-12-07: star on purchases and reminders.
-- One new column on amr_entries; the existing member-only policies cover it unchanged.
alter table public.amr_entries add column starred boolean not null default false;
