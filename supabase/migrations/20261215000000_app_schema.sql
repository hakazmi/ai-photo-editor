-- Lumo backend schema (schema `app`). RLS is ON with NO policies: the anon/authenticated roles can't read or write
-- these tables through the REST API. Only the Lambdas (DB URL, postgres role) use them.

create schema if not exists app;
revoke all on schema app from anon, authenticated;

create table if not exists app.profiles (
    user_id            uuid primary key references auth.users (id) on delete cascade,
    tier               text not null default 'none' check (tier in ('none', 'plus', 'gold')),
    tier_expires_at    timestamptz,
    daily_credits      integer not null default 0 check (daily_credits >= 0),
    daily_reset_on     date,
    purchased_credits  integer not null default 0 check (purchased_credits >= 0),
    starter_pack_used  boolean not null default false,
    created_at         timestamptz not null default now(),
    updated_at         timestamptz not null default now()
);

create table if not exists app.jobs (
    id               uuid primary key default gen_random_uuid(),
    user_id          uuid not null references auth.users (id) on delete cascade,
    look_id          text not null,
    gender           text not null default 'women' check (gender in ('women', 'men')),
    status           text not null default 'queued' check (status in ('queued', 'processing', 'done', 'failed')),
    cost             integer not null check (cost >= 0),
    spent_daily      integer not null default 0 check (spent_daily >= 0),
    spent_purchased  integer not null default 0 check (spent_purchased >= 0),
    input_key        text not null,
    result_key       text,
    error_code       text,
    provider         text,
    attempts         integer not null default 0,
    idempotency_key  text not null,
    refunded         boolean not null default false,
    created_at       timestamptz not null default now(),
    updated_at       timestamptz not null default now(),
    started_at       timestamptz,
    finished_at      timestamptz,
    unique (user_id, idempotency_key)
);
create index if not exists jobs_user_created on app.jobs (user_id, created_at desc);
create index if not exists jobs_stuck on app.jobs (status, updated_at) where status in ('queued', 'processing');

create table if not exists app.credit_ledger (
    id               bigserial primary key,
    user_id          uuid not null references auth.users (id) on delete cascade,
    delta_daily      integer not null default 0,
    delta_purchased  integer not null default 0,
    reason           text not null,
    ref              text not null unique,
    created_at       timestamptz not null default now()
);
create index if not exists credit_ledger_user on app.credit_ledger (user_id, created_at desc);

create table if not exists app.creations (
    id          uuid primary key default gen_random_uuid(),
    user_id     uuid not null references auth.users (id) on delete cascade,
    job_id      uuid unique references app.jobs (id) on delete set null,
    client_id   text,
    look_id     text not null,
    image_key   text not null,
    width       integer,
    height      integer,
    source      text not null default 'job' check (source in ('job', 'import')),
    created_at  timestamptz not null default now(),   -- when the creation was made (imports: the phone's time)
    inserted_at timestamptz not null default now(),   -- when the row was written (import daily limit)
    deleted_at  timestamptz,
    unique (user_id, client_id)
);
create index if not exists creations_user_created on app.creations (user_id, created_at desc, id desc)
    where deleted_at is null;

alter table app.profiles      enable row level security;
alter table app.jobs          enable row level security;
alter table app.credit_ledger enable row level security;
alter table app.creations     enable row level security;

revoke all on all tables in schema app from anon, authenticated;
revoke all on all sequences in schema app from anon, authenticated;
