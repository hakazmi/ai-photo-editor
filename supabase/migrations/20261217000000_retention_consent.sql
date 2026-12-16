-- B4: 3-day results (expired), server-side result deletion (deleted), activity for the daily cleanup,
-- and the AI consent the app records before the first photo is sent.
alter table app.jobs drop constraint if exists jobs_status_check;
alter table app.jobs add constraint jobs_status_check
    check (status in ('queued', 'processing', 'done', 'failed', 'expired', 'deleted'));
create index if not exists jobs_user_finished on app.jobs (user_id, finished_at desc) where status = 'done';
create index if not exists jobs_created on app.jobs (created_at);

alter table app.profiles add column if not exists last_seen_at timestamptz not null default now();
alter table app.profiles add column if not exists ai_consent_at timestamptz;
alter table app.profiles add column if not exists ai_consent_version integer;
create index if not exists profiles_last_seen on app.profiles (last_seen_at);
