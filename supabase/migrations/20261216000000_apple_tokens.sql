-- Sign in with Apple refresh tokens, kept only to revoke them when the account is deleted (Apple requirement).
-- Backend-only: RLS on with no policies, no grants to anon/authenticated.
create table if not exists app.apple_tokens (
    user_id uuid primary key references auth.users (id) on delete cascade,
    refresh_token text not null,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);
alter table app.apple_tokens enable row level security;
revoke all on app.apple_tokens from anon, authenticated;
