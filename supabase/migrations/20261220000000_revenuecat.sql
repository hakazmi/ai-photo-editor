-- Payments (staging): RevenueCat webhook state. The plan itself stays in the existing profile columns:
-- tier (= plan none/plus/gold), tier_expires_at (= expires_at), daily_credits, daily_reset_on (= the last daily grant
-- date, UTC), purchased_credits, starter_pack_used. Added here: the rest of the subscription state and an event log
-- that makes webhook processing idempotent (an event id is processed once).
alter table app.profiles add column if not exists plan_product_id text;
alter table app.profiles add column if not exists plan_period_type text;
alter table app.profiles add column if not exists plan_will_renew boolean not null default false;
alter table app.profiles add column if not exists plan_last_event_at timestamptz;

create table if not exists app.revenuecat_events (
    event_id        text primary key,
    type            text not null,
    app_user_id     text,
    product_id      text,
    environment     text,
    transaction_id  text,
    event_at        timestamptz,
    processed_at    timestamptz not null default now(),
    result          text not null
);
create index if not exists revenuecat_events_user on app.revenuecat_events (app_user_id, event_at desc);
create index if not exists revenuecat_events_txn on app.revenuecat_events (transaction_id);

alter table app.revenuecat_events enable row level security;
revoke all on app.revenuecat_events from anon, authenticated;
