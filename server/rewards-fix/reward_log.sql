-- Who changed rewards, and from where (written by the givepoints function only).
create table if not exists public.reward_log (
  id bigserial primary key,
  at timestamptz not null default now(),
  by_email text not null,
  action text not null,
  target uuid,
  amount bigint,
  item text,
  note text,
  ip text,
  ua text
);
alter table public.reward_log enable row level security;           -- no policies: browsers can't read or write it
revoke all on public.reward_log from anon, authenticated;
grant select, insert on public.reward_log to service_role;
grant usage, select on sequence public.reward_log_id_seq to service_role;
-- append-only: nobody (not even the function) can change or delete what's there
create or replace function public.reward_log_keep() returns trigger language plpgsql as $$
begin raise exception 'reward_log is append-only'; end $$;
drop trigger if exists reward_log_keep on public.reward_log;
create trigger reward_log_keep before update or delete on public.reward_log for each row execute function public.reward_log_keep();
