# Lumo backend (staging, testing phase)

AWS SAM stack `lumo-staging` (us-east-1, profile `lumo`): API Lambda (FastAPI + Mangum, Function URL) → SQS →
worker Lambda (image provider) → S3; Supabase staging Postgres (schema `app`); a sweeper every 10 minutes.

**Testing phase:** fake image provider only (no Gemini), no payments (dev endpoints stand in), staging only.
See `docs/environments.md` and the Environments section of `CLAUDE.md` for the rules.

## Layout
- `template.yaml` – the stack (parameters: `Stage`, `ImageProviderMode` fake|gemini, `StarterTestCredits`,
  `TestMode`, `MaxActiveJobsPerUser`, `SupabaseUrl`).
- `src/lumo/` – code: `api.py` (routes), `worker.py`, `sweeper.py`, `credits.py`, `jobs.py`, `library.py`,
  `account.py`, `auth.py` (JWKS/ES256), `db.py` (psycopg 3, pooler), `providers/` (fake, gemini, fal.ai slot).
- `tests/` – unit tests (local Docker Postgres + fakes) and `tests/integration/` (staging DB).
- `scripts/` – `deploy.sh`, `migrate.py`, `test.sh`, `smoke.sh` / `smoke.py`, `smoke-real.sh` (do not run).
- `../supabase/migrations/` – SQL migrations.

## Deploy (staging, always fake)
```
backend/scripts/deploy.sh
```
Packs `src/lumo` + `server/looks.json` (+ reference images) into `.build/app` (git-ignored; looks.json lives only in
the deployed artifact), builds Linux arm64 (`sam build --use-container` with Docker, otherwise manylinux2014_aarch64
wheels) and deploys with `ImageProviderMode=fake`. Prints the stack status and the Function URL.

## Database
```
cd backend && AWS_PROFILE=lumo AWS_REGION=us-east-1 .venv/bin/python scripts/migrate.py
```
Applies `supabase/migrations/*.sql` to staging (SSM `/lumo/dev/supabase_db_url`), recorded in
`app.schema_migrations`. Prints host:port only. Prod migrations are run by Haider, never by scripts here.

## Tests
```
backend/scripts/test.sh             # unit tests (needs Docker; no AWS/Supabase/Gemini)
backend/scripts/test.sh --staging   # + staging DB integration (throwaway anonymous users, cleaned up)
backend/scripts/smoke.sh            # end-to-end against the deployed Function URL (cleans up its users)
```

## Modes
- `ImageProviderMode=fake` (default): `FakeProvider` (2 s, a "TEST" gradient). The worker never builds
  `GeminiProvider` unless the mode is `gemini` (hard guard in `providers/__init__.py` and `GeminiProvider.__init__`).
- `ImageProviderMode=gemini`: **only after Haider says "green signal for Gemini".** Deploy with
  `sam deploy … --parameter-overrides ImageProviderMode=gemini …` (deploy.sh always deploys fake). Fill
  `looks.MODEL_IDS` first: looks.json names models by label ("nano banana 2.1", "nano banana 3"); unknown labels use
  `gemini-2.5-flash-image`. `scripts/smoke-real.sh` makes one real call (needs `LUMO_GEMINI_GREEN_SIGNAL=yes`).
- `TestMode=true` turns on `/v1/dev/*` and the fake provider's `test_outcome` hook (`fail`, `blocked`, `retry`).
- Payments (RevenueCat, webhooks, App Check enforcement): **only after "green signal for payments"**. The tier
  columns are ready; the App Check hook is marked in `auth.user_from_header`.

## API (`/v1`, JSON, errors `{"error": {"code", "message"}}`)
| Endpoint | |
|---|---|
| `GET /v1/health` | ok (no auth) |
| `GET /v1/me` | guest flag, tier, expiry, daily / purchased / total credits, starter_pack_eligible |
| `POST /v1/uploads` | presigned PUT `inputs/<user>/<uuid>.jpg`, image/jpeg, 5 min (optional `content_length` is signed) |
| `POST /v1/jobs` | `{look_id, input_key, idempotency_key, gender?}` → `{job_id, status}`; 402 `insufficient_credits` |
| `GET /v1/jobs/{id}` | status, error_code, `result_url` (1 h) when done; owner only (404) |
| `GET /v1/creations` | signed-in: newest first, `cursor`/`limit`, presigned URLs; guests 403 `guest_no_cloud` |
| `DELETE /v1/creations/{id}` | soft delete + S3 delete |
| `POST /v1/creations/import` | `{upload_key, look_id, created_at, client_id}`: re-encoded into library/, idempotent, 200/day |
| `POST /v1/account/linked` | after Apple/Google link: promote finished jobs (24 h) into the library; idempotent |
| `POST /v1/account/merge` | `{guest_token}`: move the guest's purchased credits + jobs once, delete the guest |
| `DELETE /v1/account` | delete S3 objects + the auth user (cascades); guests too |
| `POST /v1/dev/credits` | TestMode: `{purchased?, daily?}` |
| `POST /v1/dev/tier` | TestMode: `{tier, days?}` (allowance applies now) |

Logs: job id, look id, provider, duration, outcome only. Never prompts, keys, tokens or image data.
