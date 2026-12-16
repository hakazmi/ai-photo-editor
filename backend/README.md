# Lumo backend (staging, testing phase)

AWS SAM stack `lumo-staging` (us-east-1, profile `lumo`): API Lambda (FastAPI + Mangum, Function URL) → SQS →
worker Lambda (image provider) → S3; Supabase staging Postgres (schema `app`); a sweeper every 10 minutes and a
cleanup once a day (03:00 UTC). Full docs: [`../docs/README.md`](../docs/README.md).

**Testing phase:** fake image provider only (no Gemini), no payments (dev endpoints stand in), staging only.
See `docs/environments.md` and the Environments section of `CLAUDE.md` for the rules.

## Layout
- `template.yaml` – the stack. Parameters (defaults): `Stage` (dev), `ImageProviderMode` (fake | gemini),
  `StarterTestCredits` (100), `TestMode` (true), `MaxActiveJobsPerUser` (0 = no limit), `SupabaseUrl`,
  `AppleTeamId` (BS8MMC98Q4), `AppleKeyId` (4847NA4H66), `CloudLibraryEnabled` (false), `JobRetentionDays` (90),
  `GuestInactiveDays` (90), `UserInactiveDays` (365), `CleanupDryRun` (true).
- `src/lumo/` – code: `api.py` (routes), `jobs.py`, `worker.py`, `sweeper.py`, `cleanup.py`, `credits.py`,
  `library.py` (cloud library, off), `account.py`, `apple.py`, `auth.py` (JWKS/ES256), `db.py` (psycopg 3, pooler),
  `providers/` (fake, gemini, fal.ai slot).
- `tests/` – unit tests (local Docker Postgres + fakes) and `tests/integration/` (staging DB).
- `scripts/` – `deploy.sh`, `migrate.py`, `test.sh`, `smoke.sh` / `smoke.py`, `smoke-real.sh` (do not run).
- `../supabase/migrations/` – SQL migrations. `../scripts/putsecret.sh` – write a `/lumo/dev/*` secret.

## Deploy (staging, always fake)
```
backend/scripts/deploy.sh
```
Packs `src/lumo` into `.build/app` (git-ignored; no look data: the catalog lives in S3 `catalog/`, uploaded by
`scripts/catalog/sync_catalog.sh`), builds Linux arm64 (`sam build --use-container` with Docker, otherwise manylinux2014_aarch64
wheels) and deploys with `ImageProviderMode=fake CloudLibraryEnabled=false CleanupDryRun=true`. Prints the stack
status and the Function URL.

## Database
```
cd backend && AWS_PROFILE=lumo AWS_REGION=us-east-1 PYTHONPATH=src .venv/bin/python scripts/migrate.py
```
Applies `supabase/migrations/*.sql` to staging (SSM `/lumo/dev/supabase_db_url`), recorded in
`app.schema_migrations`. Prints host:port only. Prod migrations are run by Haider, never by scripts here.

## Tests
```
backend/scripts/test.sh             # unit tests (needs Docker; no AWS/Supabase/Gemini/Apple)
backend/scripts/test.sh --staging   # + staging DB integration (throwaway anonymous users, cleaned up)
backend/scripts/smoke.sh            # 23 end-to-end steps against the deployed Function URL (cleans up its users)
```

## Rules in force
- **Retention:** the input photo is deleted as soon as its job ends (done or failed; `inputs/` lifecycle 3 days is
  the backup). Results stay in `results/` for 3 days (lifecycle); nothing is deleted on download. A done job whose
  result is gone becomes `expired` (no refund). `GET /v1/jobs/undelivered` lists results still there.
- **Cloud library off** (`CloudLibraryEnabled=false`): no `library/` copies or `creations` rows; `/v1/creations*`
  answer 404 `feature_disabled`; `/v1/account/linked` succeeds and promotes nothing. Code, tables and tests stay.
- **AI consent:** `POST /v1/jobs` answers 403 `consent_required` until the profile has `ai_consent_at`.
- **Daily cleanup** (dry run on staging): job records > 90 days; guests inactive > 90 days and signed-in users
  inactive > 365 days (account-delete path, Apple revoke included); never anyone with purchased credits or an
  active tier. Activity = `profiles.last_seen_at` (written at most once an hour).

## Modes
- `ImageProviderMode=fake` (default): `FakeProvider` (2 s, a "TEST" gradient). The worker never builds
  `GeminiProvider` unless the mode is `gemini` (hard guard in `providers/__init__.py` and `GeminiProvider.__init__`).
- `ImageProviderMode=gemini`: **staging only, green signal 2026-12-16** (prod needs Haider's separate go):
  `backend/scripts/deploy.sh --gemini` (StarterTestCredits=0, MaxActiveJobsPerUser=3, GlobalDailyJobCap=150).
  Rollback: `backend/scripts/deploy.sh`. Costs: `backend/scripts/cost-report.sh`. Dev endpoints only for SSM
  `/lumo/dev/dev_user_ids`; test credits with `scripts/dev_credits.py <user_id> --add N`.
  `scripts/smoke-real.sh` makes one real call (needs `LUMO_GEMINI_GREEN_SIGNAL=yes`).
- `TestMode=true` turns on `/v1/dev/*` and the fake provider's `test_outcome` hook (`fail`, `blocked`, `retry`).
- Payments (RevenueCat, webhooks, App Check enforcement): **only after "green signal for payments"**. The tier
  columns are ready; the App Check hook is marked in `auth.user_from_header`.

## API (`/v1`, JSON, errors `{"error": {"code", "message"}}`)
| Endpoint | |
|---|---|
| `GET /v1/health` | ok (no auth) |
| `GET /v1/looks` | public: `{looks: [{id, kind, genders, cost}]}` from `catalog/index.json`; no prompts, models or references |
| `GET /v1/dev/jobs/{id}/request-shape` | TestMode, owner: what the worker sent (model id, prompt length + hash, images, aspect ratio) + token usage |
| `GET /v1/me` | guest flag, tier, expiry, daily / purchased / total credits, starter_pack_eligible, ai_consent_version / ai_consent_at |
| `PUT /v1/me/consent` | `{version}`: records the AI consent (time + text version) |
| `DELETE /v1/me/consent` | withdraws it (jobs answer 403 `consent_required` again) |
| `POST /v1/uploads` | presigned PUT `inputs/<user>/<uuid>.jpg`, image/jpeg, 5 min (optional `content_length` is signed) |
| `POST /v1/jobs` | `{look_id, input_key, idempotency_key, gender?}` → `{job_id, status}`; 404 `unknown_look`, 400 `gender_unavailable`, 402 `insufficient_credits`, 403 `consent_required`, 429 `too_many_active_jobs` |
| `GET /v1/jobs/undelivered` | done jobs of the last 3 days whose result still exists, with fresh `result_url`s |
| `GET /v1/jobs/{id}` | status, error_code, `result_url` (1 h) when done; `expired` when the result is gone; owner only (404) |
| `DELETE /v1/jobs/{id}/result` | one creation deleted on the phone: its result object goes, the job becomes `deleted`; 409 while running |
| `DELETE /v1/results` | Clear all / Delete my data: the user's `results/` and `inputs/` objects, finished jobs → `deleted`; `?include_active=true` also stops (and refunds) running jobs |
| `GET /v1/creations` | cloud library (off → 404 `feature_disabled`); signed-in: newest first, `cursor`/`limit`; guests 403 `guest_no_cloud` |
| `DELETE /v1/creations/{id}` | cloud library (off → 404) |
| `POST /v1/creations/import` | cloud library (off → 404) |
| `POST /v1/account/apple` | `{authorization_code}`: exchanged with Apple, refresh token stored (for revocation); guests 403 |
| `POST /v1/account/linked` | after Apple link: promotes recent results into the library (library off: promotes nothing) |
| `POST /v1/account/merge` | `{guest_token}`: move the guest's purchased credits + jobs once, delete the guest |
| `DELETE /v1/account` | revoke the Apple token (if any; failures logged), delete S3 objects + the auth user (cascades); guests too |
| `POST /v1/dev/credits` | TestMode: `{purchased?, daily?, starter_pack_used?}` |
| `POST /v1/dev/tier` | TestMode: `{tier, days?}` (allowance applies now) |

Logs: job id, look id, provider, duration, outcome; cleanup counts. Never prompts, keys, tokens, user ids or image data.
