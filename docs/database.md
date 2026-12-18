# Database (Supabase Postgres)

All app data is in schema **`app`** of the staging Supabase project. Supabase's own schema **`auth`** holds the users.
Migrations: `supabase/migrations/`.

```mermaid
erDiagram
    AUTH_USERS ||--o| PROFILES : "user_id"
    AUTH_USERS ||--o{ JOBS : "user_id"
    AUTH_USERS ||--o{ CREDIT_LEDGER : "user_id"
    AUTH_USERS ||--o{ CREATIONS : "user_id"
    AUTH_USERS ||--o| APPLE_TOKENS : "user_id"
    JOBS ||--o| CREATIONS : "job_id"
```

Every `user_id` references `auth.users(id) on delete cascade`: deleting the auth user deletes all of that user's
app rows. `creations.job_id` is `on delete set null`.

## Tables

### `app.profiles` (one row per user)

| Column | Type | Notes |
|---|---|---|
| `user_id` | uuid PK | → `auth.users` |
| `tier` | text | `none` / `plus` / `gold` |
| `tier_expires_at` | timestamptz | null for `none` |
| `daily_credits` | int ≥ 0 | reset lazily |
| `daily_reset_on` | date | UTC day of the last reset |
| `purchased_credits` | int ≥ 0 | |
| `starter_pack_used` | bool | the one-time Starter pack |
| `last_seen_at` | timestamptz | last authenticated request, written at most once an hour (daily cleanup's "activity") |
| `ai_consent_at`, `ai_consent_version` | timestamptz, int | the AI consent (null = none: `POST /v1/jobs` answers 403 `consent_required`) |
| `created_at`, `updated_at` | timestamptz | |

Written by `credits.ensure_profile` / `lock_profile` / `save_balance`, `jobs.create` (spend), `credits.refund_job`,
`account.merge`, the dev endpoints, `PUT/DELETE /v1/me/consent`, `api.touch_last_seen`. Read by `/v1/me`, every
credit operation (always `select … for update`) and the daily cleanup.

### `app.jobs`

| Column | Notes |
|---|---|
| `id` uuid PK | |
| `user_id` | → `auth.users` |
| `look_id`, `gender` (`women`/`men`) | |
| `status` | `queued` → `processing` → `done` / `failed`; later `expired` (result gone after 3 days, no refund) or `deleted` (the user deleted the result) |
| `cost`, `spent_daily`, `spent_purchased` | the split, used for the refund |
| `input_key`, `result_key` | S3 keys |
| `error_code`, `provider`, `attempts` | |
| `idempotency_key` | `unique (user_id, idempotency_key)` |
| `request_shape` (jsonb) | what the worker sent the provider: model id, prompt length + hash, images (role, bytes, size), aspect ratio, image size; never prompt text or image bytes |
| `input_tokens`, `output_tokens`, `thinking_tokens`, `est_cost_usd` | provider usage (FakeProvider: zeros) |
| `result_width`, `result_height`, `result_bytes` | the stored result as the provider sent it (never re-encoded); migration `20261219000000_result_size.sql` |
| `refunded` | set once |
| `created_at`, `updated_at`, `started_at`, `finished_at` | |

Indexes: `(user_id, created_at desc)`; a partial index on `(status, updated_at)` for queued/processing (the sweeper);
`(user_id, finished_at desc) where status = 'done'` (undelivered); `(created_at)` (cleanup).
Written by `jobs.create`, the worker, `jobs.fail_and_refund` (worker, sweeper, enqueue failure), `jobs.mark_expired`,
`jobs.delete_result(s)`, `account.merge` (moves jobs). Read by `GET /v1/jobs/{id}`, `/v1/jobs/undelivered`,
`promote_recent`, `account.delete`. Rows older than 90 days are deleted by the daily cleanup.

### `app.credit_ledger`

| Column | Notes |
|---|---|
| `id` bigserial PK | |
| `user_id` | |
| `delta_daily`, `delta_purchased` | signed changes |
| `reason` | `starter`, `spend`, `refund`, `merge`, `dev_set`, `dev_tier:<tier>` |
| `ref` | **unique**: `starter:<user>`, `spend:<job>`, `refund:<job>`, `merge:<guest>`, `dev:<uuid>` |
| `created_at` | |

Append-only. The unique `ref` makes every credit change apply at most once. Written by `credits.ledger`; read by
`account.merge` (was this guest already merged?).

### `app.creations` (cloud library: OFF, `CloudLibraryEnabled=false`; the table stays, empty on staging)

| Column | Notes |
|---|---|
| `id` uuid PK | the server's creation id (the app's `Creation.cloudId`) |
| `user_id` | |
| `job_id` | unique; set for results made by a job |
| `client_id` | the phone's creation id for imports; `unique (user_id, client_id)` |
| `look_id`, `image_key` (`library/…`), `width`, `height` | |
| `source` | `job` or `import` |
| `created_at` | when it was made (imports: the phone's time, capped at now + 5 min) |
| `inserted_at` | when the row was written (the 200 imports/day limit) |
| `deleted_at` | soft delete (the S3 object is deleted at once) |

Index: `(user_id, created_at desc, id desc) where deleted_at is null` (the paged list).
Written by the worker (signed-in users), `promote_recent`, `import_creation`, `delete_creation`. Read by
`GET /v1/creations` and `jobs.view` (signed-in users get the library copy's URL).

### `app.apple_tokens`

| Column | Notes |
|---|---|
| `user_id` uuid PK | |
| `refresh_token` | Apple refresh token, kept only to revoke it on account deletion |
| `created_at`, `updated_at` | |

Written by `apple.store_code` (upsert). Read by `apple.revoke_for_user`.

### `app.schema_migrations`

`version` (the migration file name, PK), `applied_at`. Created and used by `backend/scripts/migrate.py`.

### `auth.users` (Supabase)

The backend reads `is_anonymous` (worker, `library.is_guest_in_db`, `account.merge`) and deletes rows (merge,
Delete account). It never writes other auth tables. (The smoke test writes test users directly; see operations.)

## Why RLS is on with no policies

The anon key ships in the app, and with it anyone can call Supabase's REST API. Every `app` table has row-level
security **on** with **no policies**, and `anon` / `authenticated` have no grants on the schema, its tables or
sequences. So nothing in `app` can be read or written through the anon key. Only the Lambdas can, by connecting with
the DB URL (the `postgres` role, which bypasses RLS). All rules (credits, ownership) live in one place: the API.

## Pooler and prepared statements

The Lambdas connect through Supabase's **transaction pooler** (PgBouncer, port **6543**). Many short-lived Lambda
containers would otherwise use up Postgres connections. In transaction mode a connection can move between clients
after each transaction, so server-side prepared statements break. psycopg is opened with `prepare_threshold=None`
(never prepare) and `autocommit=True`; code wraps work in `with conn.transaction()`. One connection is reused while a
container is warm. Connection errors show only host and port, never the URL.

## Migrations

- Write a new file `supabase/migrations/<YYYYMMDDHHMMSS>_<name>.sql`. Use `create … if not exists`, enable RLS and
  `revoke all … from anon, authenticated` on every new table.
- Apply to **staging**:
  ```bash
  cd backend && AWS_PROFILE=lumo AWS_REGION=us-east-1 PYTHONPATH=src .venv/bin/python scripts/migrate.py
  ```
  It reads `/lumo/dev/supabase_db_url`, applies each new file in its own transaction, records it in
  `app.schema_migrations`, and prints file names and host:port only.
- The unit tests apply every migration to a local Postgres (`tests/conftest.py`), so a broken migration fails tests.
- Applied on staging so far: `20261215000000_app_schema.sql`, `20261216000000_apple_tokens.sql`,
  `20261217000000_retention_consent.sql` (job statuses `expired`/`deleted`, `last_seen_at`, AI consent columns),
  `20261218000000_provider_request.sql` (request shape + token usage on jobs).
- **Prod:** migrations are written as files only. **Haider reviews and runs them.** Nothing here connects to prod.

## Supabase Auth settings the app relies on

Checked on the staging project on 2026-12-15:

| Setting | Value | Why |
|---|---|---|
| Anonymous sign-ins | on | Every new install starts as a guest. |
| Apple provider | on, client id `com.syarix.lumo` | Native Sign in with Apple ID tokens. No Apple secret is needed for native tokens. |
| Manual linking | on | `linkIdentityWithIdToken` (guest → Apple, same user id). |
| JWT signing | asymmetric (ES256, JWKS) | The API verifies with the JWKS. |

TODO: confirm in the dashboard that users without an email are allowed (Apple may withhold the email); it wasn't
checked for this doc.
