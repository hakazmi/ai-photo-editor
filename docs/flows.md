# Flows

Each flow step by step, as the code does it today (staging, fake provider, no real payments, cloud library off).

- [First launch](#first-launch)
- [AI consent](#ai-consent)
- [Generation](#generation)
- [Retention: what is kept where, and for how long](#retention)
- [Undelivered recovery](#undelivered-recovery)
- [Credits](#credits)
- [Sweeper and daily cleanup](#sweeper-and-daily-cleanup)
- [Purchases (mock today)](#purchases-mock-today)
- [Sign in with Apple](#sign-in-with-apple)
- [Creations are local (cloud library off)](#creations-are-local-cloud-library-off)
- [Deleting: one creation, Clear all, Delete my data, Delete account](#deleting)
- [API errors in the app](#api-errors-in-the-app)

## First launch

No login screen: the app becomes an anonymous Supabase user on its own. The backend creates the profile the first
time it sees the user (on any call that locks the profile, usually `GET /v1/me`).

```mermaid
sequenceDiagram
    participant App
    participant Auth as Supabase Auth
    participant API as API Lambda
    participant DB as Postgres (app)
    App->>Auth: signInAnonymously()
    Auth-->>App: session (JWT, is_anonymous=true), kept in the Keychain
    App->>API: GET /v1/me (Bearer JWT)
    API->>Auth: JWKS (cached 1 h) to verify the JWT
    API->>DB: insert profile (purchased = StarterTestCredits, last_seen_at = now) if missing
    API->>DB: ledger row 'starter' (ref starter:<user>, once)
    API-->>App: {is_guest: true, total_credits: 100, ai_consent_version: null, ...}
```

- The session survives app restarts (Keychain); the SDK refreshes tokens.
- If sign-in fails (offline), the app still opens; AI actions show "Can't connect · Try again". The editor works.
- Every authenticated request updates `profiles.last_seen_at` at most once an hour (the daily cleanup's "activity").

## AI consent

Apple guideline 5.1.2(i): before the first photo is ever sent for an AI look, the app asks once.

```mermaid
sequenceDiagram
    participant User
    participant App
    participant API
    User->>App: Choose a photo / Take a selfie / Regenerate / Try again (any AI entry point)
    alt consent version on the phone = current version
        App->>App: run the action
    else no consent
        App->>User: "Your photo and AI" sheet (Agree / Not now, Privacy Policy link)
        alt Agree
            App->>App: save version + time (UserDefaults)
            App->>API: PUT /v1/me/consent {version}
            App->>App: run the waiting action
        else Not now
            App->>App: drop the action (asked again next time)
        end
    end
```

- The sheet says: the photo is sent to Google's AI (Gemini); it's deleted from our servers right after processing;
  results are kept on our servers for 3 days so they reach the phone, then deleted; created images are saved only on
  the phone.
- The server enforces it: `POST /v1/jobs` answers 403 `consent_required` while the profile has no `ai_consent_at`.
  The app never hits this in practice: after every `/v1/me` it re-sends its stored consent when the server lacks it
  (a new guest after sign-out, a merged account), and a 403 during submit re-sends it once and retries.
- **Profile → Account & data → AI photo consent** shows the same text, the Privacy Policy link, when consent was given, and **Withdraw
  consent** (cleared on the phone and with `DELETE /v1/me/consent`; AI features ask again).
- Filters and Adjust never ask: they never send a photo.
- Changing the text means bumping `AIConsent.currentVersion`: everyone is asked again.

## Generation

```mermaid
sequenceDiagram
    participant App
    participant API as API Lambda
    participant S3
    participant DB as Postgres
    participant Q as SQS
    participant W as Worker Lambda
    participant P as Provider (fake)
    App->>App: consent check; PhotoPreparation: upright, ≤2048 px, JPEG 0.92, no metadata
    App->>App: save the original as before.jpg (nothing starts if it can't), spend 1 credit locally, idempotency key
    App->>API: POST /v1/uploads {content_length}
    API-->>App: presigned PUT inputs/<user>/<uuid>.jpg (5 min)
    App->>S3: PUT photo
    App->>API: POST /v1/jobs {look_id, input_key, idempotency_key, gender}
    API->>DB: lock profile, consent?, spend (daily first), insert job, ledger 'spend'
    API->>Q: {job_id}
    API-->>App: 201 {job_id, status: queued}
    Q->>W: message (batch size 1)
    W->>DB: status = processing, attempts + 1
    W->>S3: get input (+ catalog: model, prompt, references; cached 5 min)
    W->>W: prepare input (app's upright JPEG passes through, metadata removed losslessly)
    W->>P: one request: photo → reference(s) for the gender → prompt; 2K at the closest aspect ratio
    P-->>W: result image
    W->>S3: put results/<user>/<job>.<png|jpg>: Gemini's bytes, never re-encoded (kept 3 days)
    W->>DB: status = done, result_key
    W->>S3: delete the input photo
    loop every 2 s for 20 s, then 4 s, up to 3 min
        App->>API: GET /v1/jobs/{id}
        API-->>App: status (+ result_url, 1 h, when done)
    end
    App->>S3: GET result_url
    App->>App: decode check → save the bytes as they are (after.jpg / after.png), Creation ready, GET /v1/me
```

Why an idempotency key: the app makes one per creation and sends it on every attempt, so a retry after a timeout
returns the same job and never charges twice (`unique (user_id, idempotency_key)`). Every attempt uploads the photo
again (a new `/v1/uploads` + PUT); an old input key is never reused. Regenerate and Try again start a new creation
from the original photo kept on the phone (before.jpg).

With the cloud library on (`CloudLibraryEnabled=true`, not today) the worker would also copy the result to
`library/<user>/` and insert an `app.creations` row for signed-in users.

### When things go wrong

| Case | What happens |
|---|---|
| Unknown look / gender the look can't do | `POST /v1/jobs` → 404 `unknown_look` / 400 `gender_unavailable` (the app hides those options from `GET /v1/looks`). |
| Not enough credits | `POST /v1/jobs` → 402 `insufficient_credits`; nothing spent. The app shows the paywall or credit packs. |
| No consent on the server | 403 `consent_required`; the app re-sends its stored consent once and retries. |
| Too many running looks | 429 `too_many_active_jobs` (when `MaxActiveJobsPerUser` > 0): fails at once, "You have too many looks in progress. Try again in a moment." Nothing spent. |
| Bad image | Worker fails the job `bad_input`, refunds, deletes the input. |
| Safety block | Provider raises `Blocked` → job `failed`, `error_code = blocked`, refunded, input deleted. App shows "We can't create this one". |
| Permanent provider error | `ProviderFailed` → `provider_failed`, refunded, input deleted, no retry. |
| Retryable error (429, 5xx, timeout) | Worker raises; the input stays; SQS makes the message visible again after 720 s; up to 3 receives. On the 3rd the worker fails the job `provider_unavailable`, refunds, deletes the input. |
| Worker crash / Lambda timeout 3 times | Message goes to the DLQ. The sweeper fails + refunds the job after 15 min (and deletes the input). |
| Can't enqueue | API fails the job `queue_error`, refunds, deletes the input, returns 503 `unavailable`. |
| Stuck job | Sweeper: queued/processing with no update for 15 min → `timeout`, refunded, input deleted. |
| App killed mid-job | The job keeps running on AWS. On the next launch / foreground, `resumePending()` polls the stored job id (or submits again with the same key), and undelivered recovery picks up the result. |
| Network lost / 5xx | Submit and polling retry with backoff for up to 60 s ("Waiting for connection…"), then the creation stays pending ("Can't connect right now…"). Launch / foreground tries again; a job that was already created is found by its idempotency key or by undelivered recovery. Nothing is lost or charged twice. After 15 min with no job id the creation fails locally (refunded). |
| Result download fails / doesn't decode | One delivery round (`JobStore+Download`): an immediate attempt, then retries after 2 s, 5 s and 15 s; a 403 or bytes that don't decode refetch the job for a fresh URL first. Generating shows "Saving your look…" during the round and Result opens only once the file is saved and decodes. After a failed round: "Couldn't save yet — we'll keep trying" with Try again and a way back to Creations; the card says "Ready · connect to save · N days left" when the phone has no network (`NetworkMonitor`), else "Couldn't save · tap to retry" (a tap starts a new round). Launch, foreground and undelivered recovery start a new round; never two downloads for one job. |
| Result gone (3 days) | `GET /v1/jobs/{id}` marks the job `expired` (no refund); the app shows "This result expired after 3 days and can't be downloaded." |

Refunds happen once per job (ledger `ref = refund:<job>`), back to the same buckets the credits came from. The app
also refunds locally (except `expired`), then takes the server's balance from `/v1/me` (the server wins).

## Retention

| What | Where | How long | Why |
|---|---|---|---|
| Input photo | `inputs/<user>/…` | Deleted by the worker as soon as the job ends (done, failed, deleted); 3-day lifecycle rule as a backup | Only needed while the job runs. |
| Result | `results/<user>/<job>.jpg` | 3 days (lifecycle). Nothing is deleted on download | So it reaches the phone even after a reinstall or a few offline days. |
| Job record | `app.jobs` | 90 days (`JobRetentionDays`, daily cleanup) | Support and the undelivered list; then gone. Ledger rows stay. |
| Credit ledger | `app.credit_ledger` | Until the account is deleted | The credit history. |
| Guest account | Supabase + `app.*` | Deleted after 90 days without activity (`GuestInactiveDays`), never with purchased credits or an active plan | Abandoned installs. |
| Signed-in account | Supabase + `app.*` | Deleted after 365 days without activity (`UserInactiveDays`), Apple token revoked, never with purchased credits or an active plan | Abandoned accounts. |
| Created images | The phone (SwiftData + files) | Until the user deletes them | "Created images are saved only on your phone." |
| Cloud library | `library/`, `app.creations` | Off (switch `CloudLibraryEnabled`) | Kept in code for later. |

The daily cleanup runs in dry-run mode on staging (`CleanupDryRun=true`): it logs counts and deletes nothing.

## Undelivered recovery

```mermaid
sequenceDiagram
    participant App
    participant API
    participant S3
    App->>API: GET /v1/jobs/undelivered (launch, foreground, after Apple sign-in)
    API->>S3: HEAD each recent done job's result (a missing one becomes expired)
    API-->>App: done jobs of the last 3 days with fresh result_urls
    loop each job the phone doesn't have (matched by job id)
        App->>S3: GET result_url
        App->>App: decode check, save after.jpg, new or updated Creation
    end
```

- Recovers results after a reinstall, on a new phone after Sign in with Apple (the account's jobs), or after the app
  was killed. Downloading never deletes anything on the server.
- A recovered creation has no original photo on the phone (Regenerate says so), the women's sample gender, and its
  day count starts at the job's finish time.
- Jobs deleted on this phone are remembered for 4 days (`creations.dismissedJobIds`) and never come back.

## Credits

| Bucket | Where it comes from | Rules |
|---|---|---|
| **Daily** | The plan: `plus` 5, `gold` 10, `none` 0 | Lazy reset: on any profile lock, if `daily_reset_on` < today (UTC) and the tier is active, daily = the allowance. No rollover. An expired tier becomes `none` with 0 daily. A tier set mid-day gets its allowance at once. |
| **Purchased** | Starter credits, packs, Starter pack, merge | Never expire. |

- **Spend order:** daily first, then purchased (`credits.split_spend`). The split is stored on the job.
- **Refund:** the same split goes back, exactly once. Expired results are not refunded (the result was made).
- **Ledger:** every change is a row in `app.credit_ledger` with a unique `ref`: `starter:<user>`, `spend:<job>`,
  `refund:<job>`, `merge:<guest>`, `dev:<uuid>`.
- **App side:** `CreditStore` shows the server balance (`/v1/me`), spends optimistically, and is reconciled after
  every job and purchase. In the mock world it keeps its own ledger with a local-midnight refill.

## Sweeper and daily cleanup

**Sweeper** (every 10 minutes): jobs in `queued`/`processing` with no update for 15 minutes → `failed` `timeout`,
refunded, input deleted. Why: a lost job (crash, timeout, DLQ) would otherwise keep the credit spent forever. The
worker re-checks the status before saving, so a late worker never overwrites a job that already ended.

**Cleanup** (daily, 03:00 UTC), in batches, counts only in the logs:
1. Deletes job records older than 90 days (not running ones). Ledger rows stay.
2. Deletes guests whose `last_seen_at` is older than 90 days, and signed-in users older than 365 days, through the
   Delete account path (Apple revoke, S3 objects, auth user → cascade).
3. Never deletes anyone with purchased credits > 0 or an active tier.
4. `CleanupDryRun=true` (staging): only counts. Run by hand:
   `aws lambda invoke --function-name <CleanupFunctionName> --payload '{}' out.json --profile lumo --region us-east-1`.

## Purchases (mock today)

No real payments until "green signal for payments". `BackendPurchaseService` stands in:

```mermaid
sequenceDiagram
    participant App
    participant API
    participant DB
    App->>API: GET /v1/me
    App->>API: POST /v1/dev/credits {purchased: current + pack, starter_pack_used?}
    API->>DB: set balance, ledger 'dev_set'
    Note over App,API: Plus / Gold: POST /v1/dev/tier {tier, days: 7}
    API-->>App: the new /v1/me
```

- The product list and prices come from the app's mock catalog. The dev endpoints exist only while `TestMode=true`.
- **Later:** RevenueCat replaces `BackendPurchaseService` behind the same `PurchaseService` protocol, and a webhook
  endpoint (not built) sets tiers and adds purchased credits on the server. The tier columns already exist.
- After a guest buys credits, the app shows "Keep your credits safe" once per purchase (a Sign in with Apple prompt).

## Sign in with Apple

Sign in with Apple protects **credits and plan**. Creations stay on the phone (the cloud library is off). It's offered
in Profile and after a guest's credit purchase. Never at launch, never blocking.

### Guest → Apple (link, same user id)

```mermaid
sequenceDiagram
    participant App
    participant Apple
    participant Auth as Supabase Auth
    participant API
    App->>Apple: request (name, email, SHA-256 of a random nonce)
    Apple-->>App: ID token, authorization code, name (first time only)
    App->>Auth: linkIdentityWithIdToken(provider apple, idToken, raw nonce)
    Auth-->>App: same user id, is_anonymous = false
    App->>Auth: update user metadata full_name
    App->>API: POST /v1/account/apple {authorization_code}
    Note right of API: code → Apple /auth/token, refresh token stored<br/>(revoked on account deletion)
    App->>API: POST /v1/account/linked (library off: promotes nothing)
    App->>API: GET /v1/me (credits, plan; consent re-sent if missing)
    App->>API: GET /v1/jobs/undelivered (results the account made in the last 3 days)
```

### Apple ID already has an account (new phone)

```mermaid
sequenceDiagram
    participant App
    participant Auth as Supabase Auth
    participant API
    App->>Auth: linkIdentityWithIdToken
    Auth-->>App: identity_already_exists
    App->>App: keep the guest's access token
    App->>Auth: signInWithIdToken (same Apple token; ask Apple again if refused)
    App->>API: POST /v1/account/apple {authorization_code}
    App->>API: POST /v1/account/merge {guest_token}
    Note right of API: moves the guest's purchased credits and jobs once,<br/>deletes the guest (daily credits don't move)
    App->>API: POST /v1/account/linked, GET /v1/me, GET /v1/jobs/undelivered
```

### Revoked credential and sign out

- **Sign out (Profile):** confirm sheet ("Your creations stay on this phone…") → looks still being made are dropped
  (they belong to the account; signing in again recovers finished ones for 3 days) → Supabase sign-out (local scope)
  → new anonymous guest. Finished creations stay on the phone.
- **On launch / foreground:** `getCredentialState` for the stored Apple user id; revoked or not found → signed out the
  same way.

## Creations are local (cloud library off)

| | Today (`CloudLibraryEnabled=false`, app `cloudLibraryEnabled=false`) | With the library on (later) |
|---|---|---|
| Where creations live | On the phone only, for guests and signed-in users | Server (`app.creations` + `library/<user>/`), cached on the phone |
| `GET /v1/creations*` | 404 `feature_disabled` | Paged, newest first, presigned URLs (1 h) |
| After Apple sign-in | Nothing imported; undelivered recovery only | Cloud fetch + import of local creations |
| Delete / Clear all | Local + the server result objects (below) | + `DELETE /v1/creations/{id}` |

The code (`library.py`, `JobStore+Cloud.swift`), the tables and the tests stay; both switches turn it back on.

## Deleting

| Action | On the phone | On the server |
|---|---|---|
| Delete one creation | Gone after the 5 s Undo window | `DELETE /v1/jobs/{id}/result`: the result object (if still there), job → `deleted` |
| Clear all | Ready + History gone (running looks stay) | `DELETE /v1/results`: the user's results and inputs (except running jobs'), finished jobs → `deleted` |
| Delete my data | Every creation, favourites, settings (credits and plan stay) | `DELETE /v1/results?include_active=true`: also stops running jobs (refunded) |
| Delete account | Everything, then a new guest | Below |

Deleted jobs are remembered on the phone so undelivered recovery never brings them back.

```mermaid
sequenceDiagram
    participant App
    participant API
    participant Apple
    participant S3
    participant DB
    App->>API: DELETE /v1/account
    API->>DB: read app.apple_tokens
    API->>Apple: /auth/revoke (if a token exists; failure is logged, deletion goes on)
    API->>S3: delete inputs/<user>/, results/<user>/, library/<user>/
    API->>S3: delete result keys of merged jobs under the old guest prefix
    API->>DB: delete auth.users row (cascades to profiles, jobs, ledger, creations, apple_tokens)
    API-->>App: {deleted, objects_removed, apple_revoked}
    App->>App: clear local creations, sign out, new guest
```

## API errors in the app

| Error | App behaviour |
|---|---|
| 401 from our API | Refresh the Supabase session once and retry. Still 401: "Can't verify your account. Try again." and the session is **kept** (never a new guest). Never loops. |
| Supabase: refresh token permanently invalid (`refresh_token_not_found`, already used, invalid grant, session/user not found) | The only case that can replace the session. A guest with no purchased credits (last known from `/v1/me`) gets a new guest quietly. A guest with purchased credits, or an Apple account, sees "Your session expired. Sign in with Apple to keep your credits."; a new guest starts only if they dismiss it. Each replacement is reported to `POST /v1/events/session-replaced` (a count with the reason in the API log). |
| Network error / timeout / 5xx while refreshing | A network error: retried later, the session is kept. |
| 429 (any) | Shown at once: "You have too many looks in progress. Try again in a moment." No long retry. |
| 5xx / network | Retry with backoff for up to 60 s, then show "Can't connect" and keep the job pending (polling / undelivered recovery pick it up). Never lost, never charged twice. |
| 402 | Paywall or credit packs. |
| 403 `consent_required` | Re-send the stored consent once, then retry. |
