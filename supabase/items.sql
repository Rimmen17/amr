-- AMR Jobs, 2026-12-08: item lines read from a receipt (name + amount), as a JSON array.
-- One new column on amr_entries; the existing member-only policies cover it unchanged.
alter table public.amr_entries add column items jsonb check (items is null or jsonb_typeof(items) = 'array');
