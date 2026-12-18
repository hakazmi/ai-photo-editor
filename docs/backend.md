# Backend code

Python 3.12 on AWS Lambda (arm64). FastAPI behind Mangum for HTTP, plain handlers for the worker and sweeper.
Dependencies (`backend/requirements.txt`): fastapi, mangum, psycopg 3 (binary), PyJWT[crypto], Pillow. boto3 comes
with the Lambda runtime.

## Folder map

| Path | What it is |
|---|---|
| `backend/template.yaml` | The SAM stack: parameters, Lambdas, SQS, S3, log groups, IAM. |
| `backend/requirements.txt` | Runtime dependencies (packed into the Lambda). |
| `backend/requirements-dev.txt` | + boto3, pytest, httpx for local tests. |
| `backend/pytest.ini` | Test settings; `staging`-marked tests are skipped by default. |
| `backend/README.md` | Short quick-start. |
| `backend/src/lumo/` | The code (modules below). |
| `backend/src/lumo/providers/` | Image providers: `base.py`, `fake.py`, `gemini.py`, selection in `__init__.py`. |
| `backend/scripts/deploy.sh` | Builds and deploys `lumo-staging` (always `ImageProviderMode=fake`). |
| `backend/scripts/migrate.py` | Applies `supabase/migrations/*.sql` to the staging DB. |
| `backend/scripts/test.sh` | Unit tests (local Docker Postgres); `--staging` adds the staging DB tests. |
| `backend/scripts/smoke.sh` / `smoke.py` | 23-step end-to-end check against the deployed Function URL. |
| `backend/scripts/smoke-real.sh` | One real Gemini call. **Do not run** before "green signal for Gemini". |
| `backend/tests/conftest.py` | Local Postgres + stub `auth.users`, applies all migrations, swaps S3/SQS fakes. |
| `backend/tests/helpers.py` | In-memory S3/SQS fakes, test users, a JPEG with GPS EXIF. |
| `backend/tests/test_*.py` | `test_api` (HTTP layer), `test_auth` (JWT), `test_credits` (credit math), `test_jobs` (jobs + worker + sweeper + Gemini guard), `test_account` (library, import, merge, delete), `test_apple` (Sign in with Apple, Apple mocked), `test_retention` (input deletion, 3-day expiry, undelivered, result deletion, library on/off, consent, last_seen, daily cleanup). |
| `backend/tests/integration/test_staging.py` | Against the staging DB (throwaway users, cleaned up). |
| `backend/tests/helpers.py` `seed_catalog` | A test catalog put into the fake S3 for each test (placeholder prompts). |
| `backend/.build/`, `backend/.aws-sam/` | Build output. Git-ignored. Contains no look data (deploy.sh refuses if it does). |
| `scripts/catalog/` (repo root) | `build_catalog.py` (report / build), `sync_catalog.sh` (validate → build → upload to S3 `catalog/`), `look_ids.json` (folder → look id), `reference_overrides.json` (decided reference genders). |
| `supabase/migrations/*.sql` | Database migrations (schema `app`). |

## Modules (`backend/src/lumo/`)

| Module | What it does | Main parts | Talks to |
|---|---|---|---|
| `handlers.py` | Lambda entry points. | `api` (Mangum around the FastAPI app), `worker`, `sweeper`, `cleanup` | the modules below |
| `api.py` | All HTTP routes, request models, error handlers, dev endpoints. | `app`, `current_user`, `require_test_mode` | everything |
| `config.py` | Settings from env vars; secrets from SSM (decrypted, cached per container). Refuses any stage but `dev`. | `secret(name)`, switches (`CLOUD_LIBRARY_ENABLED`, cleanup days, `CLEANUP_DRY_RUN`), constants (8 MB upload limit, 5 min upload URL, 1 h result URL, 3-day results, 1 h last_seen interval, 200 imports/day, 15 min stuck) | SSM |
| `auth.py` | Verifies the Supabase access token. | `verify`, `user_from_header`, `User(id, is_guest)`; App Check hook | Supabase JWKS |
| `db.py` | One warm Postgres connection per container through the pooler; safe error messages. | `conn`, `connect_kwargs`, `DBConnectError`, `use_dsn` (tests) | Supabase Postgres |
| `credits.py` | Credit rules (pure functions) and locked DB helpers. | `refreshed`, `with_tier`, `split_spend`, `lock_profile`, `ledger`, `refund_job` | `app.profiles`, `app.credit_ledger` |
| `jobs.py` | Create (consent + spend + enqueue, idempotent), read (marks `expired` when the result is gone), undelivered list, fail + refund (deletes the input), result deletion. | `create`, `get`, `view`, `mark_expired`, `undelivered`, `delete_results`, `delete_result`, `delete_input`, `fail_and_refund`, `check_upload` | DB, S3, SQS, `looks` |
| `worker.py` | Processes one SQS message: prepare the input (`images.prepare_input`), provider, save the provider's bytes to `results/` (lossless metadata removal only; never re-encoded; pixel and byte size recorded on the job), (library copy only when the library is on), mark done, delete the input. | `handler`, `process` | DB, S3, provider |
| `sweeper.py` | Fails + refunds jobs stuck for 15 min (input deleted). | `sweep`, `handler` | DB, S3 |
| `cleanup.py` | Daily: old job records, inactive guests / users via `account.delete`; never paying users; dry-run mode. | `run`, `old_jobs`, `inactive_users`, `handler` | DB, S3, Apple (revoke) |
| `library.py` | Cloud library for signed-in users, behind `CLOUD_LIBRARY_ENABLED` (off: 404 `feature_disabled`, `promote_recent` returns 0). | `require_enabled`, `list_creations`, `delete_creation`, `import_creation`, `promote_recent`, `is_guest_in_db` | `app.creations`, `auth.users`, S3 |
| `account.py` | Merge a guest into an account; delete an account. | `merge`, `delete` | DB, S3, `apple` |
| `apple.py` | Sign in with Apple server side: client secret JWT, code exchange, revoke. | `client_secret`, `exchange_code`, `revoke`, `store_code`, `revoke_for_user`; `HTTP` is swapped in tests | Apple, `app.apple_tokens`, SSM |
| `catalog.py` | Loads the look catalog from S3 `catalog/` and caches it 5 min. API: `index()` / `info()` (ids, kinds, genders, cost from `index.json`). Worker: `get()` (model id, prompts, reference keys from `catalog.json`), `reference()` (image bytes). `Look.__repr__` never prints prompts. | `index`, `info`, `full`, `get`, `reference`, `LookInfo`, `Look`, `cache` | S3 |
| `providers/request.py` | Builds the ONE provider request: user photo → reference(s) for the gender → the gender's prompt; output at the look's size (stack `OutputImageSize` 2K, or catalog `output_size`) at the closest supported aspect ratio; `shape()` (no prompt text, no bytes). | `build`, `closest_ratio`, `ProviderRequest`, `ImagePart` | |
| `images.py` | User photos: `prepare_input` (an upright JPEG ≤ 2048 px passes through with metadata removed losslessly; else one re-encode at q92). Results: `strip_metadata(keep_provenance=True)` drops EXIF/IPTC/comments (JPEG) or eXIf/tEXt/zTXt/tIME (PNG) at the byte level, keeping pixels, ICC, XMP and C2PA. | `prepare_input`, `strip_metadata`, `reencode`, `size_of`, `BadImage` | Pillow |
| `storage.py` | S3 wrapper (SigV4 presigned URLs). | `presign_put`, `presign_get`, `size`, `get`, `put`, `copy`, `delete`, `delete_prefix` | S3 |
| `queue.py` | SQS wrapper. | `send` | SQS |
| `errors.py` | `APIError(status, code, message)` and helpers. | `not_found`, `bad_request` | |

Catalog structure (field names only). `catalog.json`: `schema_version`, `version`, `generated_at`, `looks[]` with `id`,
`kind`, `model_id`, `genders`, `prompts {women, men}`, `references {women: [s3 key], men: [s3 key]}`, `cost`,
`output {image_size}`. `index.json`: the same header and `looks[]` with only `id`, `kind`, `genders`, `cost`.

## Endpoints

All under the Function URL, JSON. "Guest" means any valid Supabase token; "Signed-in" means a non-anonymous token.

| Method | Path | Auth | Handler | Tables | Main errors |
|---|---|---|---|---|---|
| GET | `/v1/health` | none | `api.health` | none | — |
| GET | `/v1/me` | guest | `api.me` | profiles, credit_ledger | 401 |
| PUT | `/v1/me/consent` | guest | `api.give_consent` | profiles | 400 |
| DELETE | `/v1/me/consent` | guest | `api.withdraw_consent` | profiles | — |
| POST | `/v1/uploads` | guest | `api.uploads` | none (S3 presign) | 400, 401 |
| GET | `/v1/looks` | none | `api.looks_list` → `catalog.index` | none (S3 `catalog/index.json`) | — |
| GET | `/v1/dev/jobs/{job_id}/request-shape` | guest, TestMode, owner | `api.dev_request_shape` | jobs | 404 |
| POST | `/v1/jobs` | guest | `api.create_job` → `jobs.create` | profiles, jobs, credit_ledger | 404 `unknown_look`, 400 `gender_unavailable`, 400, 402 `insufficient_credits`, 403 `consent_required`, 404 (look / upload), 413 `upload_too_large`, 429 `too_many_active_jobs`, 503 `daily_capacity_reached` (gemini mode, `GlobalDailyJobCap`), 503 `unavailable` |
| GET | `/v1/jobs/undelivered` | guest (own jobs) | `api.undelivered_jobs` → `jobs.undelivered` | jobs | — |
| GET | `/v1/jobs/{job_id}` | guest (owner only) | `api.get_job` → `jobs.get`, `jobs.view` | jobs (+ creations when the library is on) | 404 |
| DELETE | `/v1/jobs/{job_id}/result` | guest (owner only) | `api.delete_job_result` → `jobs.delete_result` | jobs | 404, 409 `job_running` |
| DELETE | `/v1/results` | guest | `api.delete_results` → `jobs.delete_results` (`?include_active=true`) | jobs, profiles, credit_ledger (refunds) | — |
| GET | `/v1/creations` | signed-in, library on | `api.list_creations` → `library.list_creations` | creations | 404 `feature_disabled` (off), 400 bad cursor, 403 `guest_no_cloud` |
| DELETE | `/v1/creations/{creation_id}` | signed-in, library on | `api.delete_creation` → `library.delete_creation` | creations | 404 `feature_disabled` (off), 403, 404 |
| POST | `/v1/creations/import` | signed-in, library on | `api.import_creation` → `library.import_creation` | creations | 404 `feature_disabled` (off), 400, 403, 404, 413, 429 `import_limit` |
| POST | `/v1/account/apple` | signed-in | `api.account_apple` → `apple.store_code` | apple_tokens | 400, 403 `guest_no_apple`, 502 `apple_exchange_failed` |
| POST | `/v1/events/session-replaced` | guest | `api.session_replaced` | none (log line `{"event": "session_replaced", "reason", "guest"}`) | 400 unknown reason |
| POST | `/v1/account/linked` | signed-in | `api.account_linked` → `library.promote_recent` (library off: returns 0) | jobs, creations | 403 |
| POST | `/v1/account/merge` | signed-in (+ guest token in body) | `api.account_merge` → `account.merge` | profiles, jobs, credit_ledger, auth.users | 400 `not_a_guest`, 403 `guest_cannot_merge`, 404 `guest_not_found` |
| DELETE | `/v1/account` | guest or signed-in | `api.account_delete` → `account.delete` | apple_tokens, jobs, auth.users (cascade) | 401 |
| POST | `/v1/dev/credits` | TestMode + allowlist (SSM `dev_user_ids`) | `api.dev_credits` | profiles, credit_ledger | 404 when TestMode is off |
| POST | `/v1/dev/tier` | TestMode + allowlist | `api.dev_tier` | profiles, credit_ledger | 404 when TestMode is off |

Every endpoint with auth can also return 401 `unauthorized` / `token_expired`, and updates
`profiles.last_seen_at` at most once an hour (`api.touch_last_seen`). There is no endpoint that lists looks
or returns prompts, and the FastAPI docs pages are switched off.

### Examples (placeholder values)

```http
GET /v1/health
→ 200 {"ok": true}

GET /v1/me
→ 200 {"user_id": "<uuid>", "is_guest": true, "tier": "none", "tier_expires_at": null,
       "daily_credits": 0, "purchased_credits": 100, "total_credits": 100, "starter_pack_eligible": true,
       "ai_consent_version": 1, "ai_consent_at": "<iso>"}

PUT /v1/me/consent {"version": 1}        → 200 (the /v1/me body)
DELETE /v1/me/consent                    → 200 (the /v1/me body, consent null)

GET /v1/jobs/undelivered
→ 200 {"jobs": [{"job_id": "<uuid>", "status": "done", "look_id": "<look id>", "finished_at": "<iso>",
                 "result_url": "<presigned URL>", "result_expires_in": 3600, ...}]}

DELETE /v1/jobs/<job_id>/result          → 200 {"deleted": true}
DELETE /v1/results?include_active=false  → 200 {"deleted": true, "jobs_marked": 3, "objects_removed": 4}

POST /v1/uploads {"content_length": 412345}
→ 200 {"upload_url": "<presigned S3 URL>", "method": "PUT",
       "headers": {"Content-Type": "image/jpeg", "Content-Length": "412345"},
       "key": "inputs/<user>/<uuid>.jpg", "expires_in": 300, "max_bytes": 8388608}

POST /v1/jobs {"look_id": "<look id>", "input_key": "inputs/<user>/<uuid>.jpg",
               "idempotency_key": "<uuid>", "gender": "women"}
→ 201 {"job_id": "<uuid>", "status": "queued", "created": true}    (200 + created false on a repeat)

GET /v1/jobs/<job_id>
→ 200 {"job_id": "<uuid>", "status": "done", "look_id": "<look id>", "error_code": null, "cost": 1,
       "refunded": false, "created_at": "<iso>", "finished_at": "<iso>",
       "result_url": "<presigned URL>", "result_expires_in": 3600}

GET /v1/creations?limit=50&cursor=<cursor>       (library on; off → 404 {"error": {"code": "feature_disabled", ...}})
→ 200 {"creations": [{"id": "<uuid>", "look_id": "<look id>", "job_id": "<uuid or null>",
       "client_id": "<string or null>", "width": 1024, "height": 1365, "created_at": "<iso>",
       "url": "<presigned URL>"}], "next_cursor": "<opaque or null>"}

DELETE /v1/creations/<id>
→ 200 {"deleted": true}

POST /v1/creations/import {"upload_key": "inputs/<user>/<uuid>.jpg", "look_id": "<look id>",
                           "created_at": "<iso>", "client_id": "<local creation id>"}
→ 201 {"creation": {...same shape as above...}, "created": true}    (200 + created false on a repeat)

POST /v1/account/apple {"authorization_code": "<code from Apple>"}
→ 200 {"stored": true}

POST /v1/account/linked
→ 200 {"promoted": 2}

POST /v1/account/merge {"guest_token": "<guest access token>"}
→ 200 {"merged": true, "moved_purchased_credits": 40, "moved_jobs": 3}

DELETE /v1/account
→ 200 {"deleted": true, "objects_removed": 7, "apple_revoked": true}

POST /v1/dev/credits {"purchased": 120, "daily": null, "starter_pack_used": true}
POST /v1/dev/tier {"tier": "gold", "days": 7}
→ 200 (the same body as GET /v1/me)
```

Upload rules: the key must be under `inputs/<caller>/`, exist and be ≤ 8 MB (larger objects are deleted, 413).
`content_length`, when sent, is signed into the PUT URL.

## Image providers

```mermaid
classDiagram
    class ImageProvider {
        +String name
        +generate(image, width, height, look, gender, test_outcome) ProviderResult
    }
    class FakeProvider {
        +String name = fake
    }
    class GeminiProvider {
        +String name = gemini
    }
    class ProviderResult {
        +bytes data
        +String content_type
        +String ext
    }
    ImageProvider <|-- FakeProvider
    ImageProvider <|-- GeminiProvider
    ImageProvider ..> ProviderResult
```

- **Exceptions decide what the worker does:** `Blocked` → fail `blocked`; `ProviderFailed` → fail `provider_failed`;
  `Retryable` (429, 5xx, timeout) → raise so SQS retries; the last receive fails `provider_unavailable`.
- **FakeProvider** (used now): sleeps 2 s, returns a gradient JPEG (long edge 1024, the input's aspect ratio) with
  "TEST" and the look id. With `TestMode`, `test_outcome` = `fail` / `blocked` / `retry` forces each path.
- **FakeProvider** also keeps the request's shape; the worker saves it on the job (`request_shape`) with zero token
  usage. `GET /v1/dev/jobs/{id}/request-shape` (TestMode, owner) shows it.
- **GeminiProvider** (live on staging since 2026-12-16): `body(request)` = REST camelCase: the images in the request's
  order as `inlineData {mimeType, data}`, then `{text}`; `generationConfig.responseModalities = ["IMAGE"]`,
  `imageConfig {aspectRatio, imageSize}` (2K by default). 90 s HTTP timeout, key from SSM `gemini_api_key`. `parse` skips
  `thought` parts and takes the last real image; `promptFeedback.blockReason`, a safety / no-image `finishReason`
  (`BLOCKED_FINISH`) or no image → `Blocked` (refund, no retry); 429/5xx/timeout → `Retryable` (SQS, max 3 attempts);
  other 4xx → `ProviderFailed`. `API_MODELS` maps `gemini-nano-banana-2.1` / `-3` to the same API names (confirmed with
  list-models). `usage` prices input $1.50, text/thinking output $7.50, image output $30 per 1M tokens
  (`candidatesTokensDetails` by modality; without a breakdown a 2K image counts as 1,680 image tokens ≈ $0.05) and
  saves the estimate on the job.
- **The guard:** `providers.get_provider` returns `GeminiProvider` only when the deployed `IMAGE_PROVIDER_MODE` is
  `gemini`, and `GeminiProvider.__init__` raises `GeminiDisabled` otherwise. In fake mode nothing can reach Gemini,
  whatever a job or look says. `test_jobs.py` checks this.
- **fal.ai slot:** a `FalProvider` would sit in `providers/__init__.py` as a fallback when Gemini keeps failing with
  `Retryable`. Not built.

## Auth

```mermaid
flowchart LR
    H["Authorization: Bearer token"] --> A{"alg?"}
    A -- "ES256 / RS256" --> J["key from Supabase JWKS<br/>cached, 1 h lifespan"]
    A -- "HS256" --> L{"LEGACY_JWT_SECRET=true?"}
    L -- no --> R401["401 unauthorized"]
    L -- yes --> S["SSM supabase_jwt_secret"]
    J --> D["decode: aud = authenticated,<br/>iss = SUPABASE_URL/auth/v1,<br/>exp/sub/aud/iss required,<br/>30 s leeway"]
    S --> D
    D --> U["User(id = sub, is_guest = is_anonymous)"]
```

- Staging signs tokens with ES256, so the HS256 path is off (`LEGACY_JWT_SECRET` isn't set and there is no
  `supabase_jwt_secret` in SSM).
- Expired tokens give 401 `token_expired`; anything else 401 `unauthorized`.
- `is_anonymous` from the token decides guest vs signed-in for the request. The worker re-reads
  `auth.users.is_anonymous` at save time, because a user can sign in while a job runs.
- **App Check hook:** marked in `auth.user_from_header`. Not enforced until "green signal for payments".

## Errors

Every error body is `{"error": {"code": "<code>", "message": "<text>"}}`. Validation errors are 400 `bad_request`
(field names only), unknown routes 404 `not_found`, anything unexpected 500 `internal` (only the exception type is
logged).

How the app maps them (`BackendError.from` in `APIClient.swift`, `FailureReason(backendCode:)`):

| Backend | App |
|---|---|
| 402 / `insufficient_credits` | `.insufficientCredits` → the creation fails as "no credits", paywall or packs open |
| `blocked` (job `error_code`) | `.unsafeContent`: "We can't create this one" |
| job `expired` | `.expired`: "This result expired after 3 days and can't be downloaded." (no refund) |
| `no_face` | `.noFace`. The server never sends it: the mapping is kept for the **on-device** face check (`FaceCheck`), which warns on Confirm Photo. |
| other job `error_code` (`timeout`, `provider_failed`, `provider_unavailable`, `bad_input`, `look_not_found`, `queue_error`) | `.system` (generic failure, credits refunded) |
| 403 `consent_required` | `.consentRequired`: the stored consent is re-sent once, then the submit retries |
| 403 `guest_no_cloud` | `.guestNoCloud` |
| 404 | `.notFound` (polling: the creation fails) |
| 401 | `APIClient` refreshes the session once and retries; a second 401 calls `onUnauthorized` ("Can't verify your account. Try again."; the session is kept) and throws `.unauthorized`. Never loops, never replaces the session. Only `IdentityError.sessionInvalid` from Supabase (refresh token permanently invalid) calls `onSessionInvalid` → `BackendSession.handleSessionInvalid` (see flows.md). |
| 429 (any code) | `.rateLimited`: the creation fails at once as `.busy`: "You have too many looks in progress. Try again in a moment." |
| ≥ 500, network errors | transient: retried with backoff and the same idempotency key for up to 60 s, then the creation stays pending ("Can't connect") until launch / foreground |
| anything else | `.server(status, code)` |
