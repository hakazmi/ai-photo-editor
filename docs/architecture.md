# Architecture

Lumo is an iPhone app that applies AI "looks" to a photo. The phone prepares the photo, a small AWS backend runs the
generation, and Supabase holds accounts and data.

## The whole system

```mermaid
flowchart LR
    subgraph Phone["iPhone app"]
        App["Lumo app<br/>SwiftUI + SwiftData"]
    end

    subgraph Supabase["Supabase (staging project)"]
        Auth["Supabase Auth<br/>anonymous + Apple"]
        PG[("Postgres<br/>schema app")]
    end

    subgraph AWS["AWS us-east-1 · stack lumo-staging"]
        URL["Function URL<br/>(public HTTPS)"]
        API["API Lambda<br/>FastAPI + Mangum"]
        SQS["SQS JobsQueue"]
        DLQ["SQS JobsDLQ"]
        Worker["Worker Lambda"]
        Sweeper["Sweeper Lambda"]
        EB["EventBridge rule<br/>rate 10 minutes"]
        Cleanup["Cleanup Lambda"]
        EB2["EventBridge rule<br/>daily 03:00 UTC"]
        S3[("S3 MediaBucket<br/>inputs/ (until the job ends)<br/>results/ (3 days)")]
        SSM["SSM Parameter Store<br/>/lumo/dev/*"]
    end

    Provider["Image provider<br/>FakeProvider now<br/>Gemini later"]
    Apple["Apple ID servers"]

    App -- "sign in, get JWT" --> Auth
    App -- "HTTPS + Bearer JWT" --> URL --> API
    API -- "verify JWT (JWKS)" --> Auth
    API -- "SQL via pooler" --> PG
    API -- "presigned PUT/GET, copy, delete" --> S3
    API -- "send job message" --> SQS
    API -- "code exchange / revoke" --> Apple
    App -- "PUT photo / GET result<br/>(presigned URLs)" --> S3
    SQS --> Worker
    SQS -. "after 3 failed receives" .-> DLQ
    Worker -- "read input, write result" --> S3
    Worker -- "job status, creations" --> PG
    Worker -- "generate" --> Provider
    EB --> Sweeper -- "fail + refund stuck jobs" --> PG
    EB2 --> Cleanup -- "old jobs, inactive accounts<br/>(dry run on staging)" --> PG
    Worker -- "delete input when the job ends" --> S3
    API & Worker & Sweeper & Cleanup -. "secrets at cold start" .-> SSM
```

The app never talks to the database directly. It signs in with Supabase Auth, then sends every request to the API
with the Supabase access token. Photos go straight between the phone and S3 through short-lived presigned URLs, so
large files never pass through the API Lambda.

## What runs where

| Where | What |
|---|---|
| **Phone** | UI; the AI consent screen; photo preparation (upright, ≤ 2048 px, JPEG, no metadata); on-device face check; the Filters/Adjust editor (fully offline, free); **the only copy of created images** (SwiftData + files); Sign in with Apple sheet. |
| **AWS** | API Lambda (all HTTP endpoints), Worker Lambda (one generation per SQS message), Sweeper Lambda (every 10 min), Cleanup Lambda (daily), SQS queue + dead-letter queue, one private S3 bucket (inputs until the job ends, results for 3 days), SSM secrets, CloudWatch logs. |
| **Supabase** | Auth (anonymous guests, Sign in with Apple, JWT signing keys/JWKS) and Postgres (schema `app`: profiles incl. AI consent and last activity, jobs, credit ledger, Apple tokens; `creations` unused while the cloud library is off). |
| **Apple** | Sign in with Apple; the backend exchanges and revokes Apple refresh tokens. |

## Environments

| | Staging | Prod |
|---|---|---|
| AWS stack | `lumo-staging` (us-east-1, profile `lumo`) | not created yet |
| SSM prefix | `/lumo/dev/*` | `/lumo/prod/*` (owner only) |
| Supabase | staging project | prod project (owner only) |
| App build | Debug (default `SUPABASE_ENV = staging`) | Release |
| `.env` file | `.env.staging` | `.env.prod` (never read by Claude Code) |

Guard rails in code: `template.yaml` only allows `Stage=dev`, and `config.py` raises at import if `STAGE` is not
`dev`, so this code can't run against prod by accident.

**Rule:** Claude Code works only against staging. It never reads `.env.prod`, never uses `/lumo/prod/*`, and never
runs commands against the prod database or prod Supabase project. Prod migrations are written as files; Haider
reviews and runs them.

## Current phase switches

These are stack parameters (`template.yaml`), passed to every Lambda as environment variables. Values below are what
the deployed stack has now.

| Switch | Now | What it does |
|---|---|---|
| `ImageProviderMode` | `gemini` (staging, since 2026-12-16) | `fake` = 2 s gradient image with "TEST". `gemini` = real Gemini calls. |
| `TestMode` | `true` | Turns on `/v1/dev/*` and the `test_outcome` hook, **only for user ids in SSM `/lumo/dev/dev_user_ids`** (404 for everyone else). |
| `StarterTestCredits` | `0` (gemini) / `100` (fake) | Purchased credits every NEW profile gets. |
| `MaxActiveJobsPerUser` | `3` (gemini) / `0` (fake) | Limit on queued + processing jobs per user; `0` = no limit. |
| `OutputImageSize` | `2K` | Gemini output size for every look (a catalog look may set `output_size`). Results are stored and saved without re-encoding. |
| `GlobalDailyJobCap` | `150` | Real (gemini) jobs per UTC day across all users; then 503 `daily_capacity_reached`, nothing spent (≈ $7.50/day worst case). |
| `AppleTeamId` / `AppleKeyId` | `BS8MMC98Q4` / `4847NA4H66` | Sign in with Apple client secret (not secrets; the key itself is in SSM). |
| `CloudLibraryEnabled` | `false` | Signed-in users' cloud library (`library/` + `app.creations`, `/v1/creations*`). Off: Creations are local-only; the app has the same switch (`AppConfig.cloudLibraryEnabled`). |
| `JobRetentionDays` | `90` | Daily cleanup deletes job records older than this. |
| `GuestInactiveDays` / `UserInactiveDays` | `90` / `365` | Daily cleanup deletes inactive guests / signed-in users (never paying ones). |
| `CleanupDryRun` | `true` | The cleanup only logs counts. |

The retention rules (inputs deleted when the job ends, results kept 3 days, `expired`, undelivered recovery) and
the AI consent are in [flows.md](flows.md#retention).

Two green-signal rules (Haider's words, nothing else unlocks them):

- **"green signal for Gemini"**: given for **staging only** on 2026-12-16 (`deploy.sh --gemini`). Prod needs Haider's
  separate go. Claude Code makes no generation calls itself; rollback is `backend/scripts/deploy.sh` (fake).
- **"green signal for payments"**: until then, no RevenueCat, no webhooks, no App Check enforcement. Purchases go
  through the dev endpoints.

### Must change before prod

- `StarterTestCredits=0` (or a deliberate small number).
- `TestMode=false`: the dev endpoints return 404 and the `test_outcome` hook is ignored.
- Real payments (RevenueCat + webhooks) replace `/v1/dev/*`; App Check enforced in `auth.user_from_header`.
- `MaxActiveJobsPerUser` above 0.
- `CleanupDryRun=false` once the dry-run counts look right.
- `lumo.syarix.com` live (DNS CNAME at the domain provider): `AppConfig.privacyURL` / `termsURL` / `supportURL`
  point there (the consent screen, paywall, onboarding and Profile link to them).
- A prod stage: `Stage` allowed values and the `STAGE != "dev"` guard in `config.py` must be changed on purpose.

The full list is in [operations.md](operations.md#before-prod).
