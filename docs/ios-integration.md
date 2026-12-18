# iOS integration

How the app is configured and which classes talk to the backend. Rules for the files are in
[environments.md](environments.md).

## Config

```mermaid
flowchart LR
    E1[".env.staging<br/>(git-ignored)"] --> G["scripts/gen-config.sh"]
    E2[".env.prod<br/>(git-ignored, owner only)"] -. "Release only" .-> G
    L["local.xcconfig<br/>SUPABASE_ENV = staging"] --> G
    G --> X["Config/Supabase.generated.xcconfig<br/>(git-ignored)"]
    X --> C["Config/Supabase.xcconfig<br/>Debug = SUPABASE_ENV, Release = prod"]
    C --> P["Info.plist<br/>SupabaseURL, SupabaseAnonKey, LumoAPIURL"]
    P --> A["AppConfig.supabaseURL / supabaseAnonKey / apiBaseURL"]
```

- `gen-config.sh` reads **only** `SUPABASE_URL`, `SUPABASE_ANON_KEY` and `LUMO_API_URL` (all public) and writes
  them per env into `Config/Supabase.generated.xcconfig`. It runs as the XcodeGen `preGenCommand`, as a scheme
  pre-action, and as a build phase with `--check` (fails a Release build without prod values, and fails when the
  values in this build are stale).
- **Debug** uses `SUPABASE_ENV` from `local.xcconfig` (created as `staging` if missing). **Release** always uses prod.
- `LUMO_API_URL` is the stack's Function URL (output `FunctionUrl`).
- `LUMO_ENV_DIR=<folder>` reads the `.env` files from another folder (build tests with fake values).
- The app never gets a secret: no DB URL, no service key, no Apple key, no Gemini key. Empty values → the app runs
  its mock services.

## The backend layer

```mermaid
flowchart TB
    Root["RootView<br/>(picks live or mock world)"] --> Session["BackendSession"]
    Root --> Jobs["JobStore"]
    Root --> Purchases["PurchaseStore"]
    Session --> Identity["IdentityProvider<br/>SupabaseIdentity / MockIdentity"]
    Session --> Backend["BackendService<br/>LiveBackend"]
    Session --> Credits["CreditStore"]
    Session -. "weak" .-> Jobs
    Backend --> Client["APIClient"]
    Client -. "bearer token" .-> Identity
    Jobs --> Gen["GenerationService<br/>LiveGenerationService / MockGenerationService"]
    Gen --> Backend
    Jobs -- "cloud (library on only)" --> Backend
    Root --> Consent["AIConsent"]
    Consent --> Backend
    Purchases --> PS["PurchaseService<br/>BackendPurchaseService / MockPurchaseService"]
    PS --> Backend
```

| Class (file) | What it does |
|---|---|
| `APIClient` (`Data/Backend/APIClient.swift`) | HTTP to the Function URL: bearer token from the Supabase session, snake_case JSON, `{error:{code,message}}` → `BackendError` (incl. `.rateLimited`, `.consentRequired`, `.unauthorized`). A 401 refreshes the session once and retries; a second one calls `onUnauthorized` ("Can't verify your account", the session is kept). Only Supabase's permanent "refresh token invalid" calls `onSessionInvalid` (`BackendSession+Auth.swift`: quiet new guest only without purchased credits, otherwise the "Your session expired" sheet first). Never logs tokens or bodies. |
| `BackendService` (`BackendService.swift`) | Protocol for every endpoint (me, uploads, jobs, creations, account, dev) + the response types. |
| `LiveBackend` (`LiveBackend.swift`) | `BackendService` over `APIClient`; the S3 PUT of the photo. |
| `BackendSession` (`BackendSession.swift`, `+Account.swift`) | The connection and the account: anonymous sign-in, connection state (`connecting/connected/offline`), `/v1/me` → `CreditStore`, Sign in with Apple (link / merge), sign out, revoked-credential check, Delete account, cloud sync. `whenConnected` gates AI actions. |
| `IdentityProvider` (`Data/Account/Identity.swift`) | Protocol for auth: current user, access token, anonymous sign-in, `linkApple`, `signInApple`, `setFullName`, `signOut`. Also `AppleNonce`, `AppleCredential`, `AppleCredentialChecker`. |
| `SupabaseIdentity` (`Data/Backend/SupabaseIdentity.swift`) | The live identity: supabase-swift `AuthClient` (`linkIdentityWithIdToken`, `signInWithIdToken` with `OpenIDConnectCredentials(provider: .apple, …)`). Session in the Keychain. |
| `MockIdentity` (`Data/Account/MockIdentity.swift`) | In-memory identity for the mock world and unit tests. |
| `AppleSignInButton`, `AppleAuthorizer` (`Features/Account/`) | Apple's button with a fresh nonce; re-asking Apple on the merge path. `-mockAppleSignIn` signs in with a sample account (UI tests). |
| `GenerationService` → `LiveGenerationService` (`LiveGenerationService.swift`) | Upload (always a new one) → PUT → `POST /v1/jobs` (idempotency key) → `GET /v1/jobs/{id}` mapped to `JobStatus` (`expired` → `.failed(.expired)`); `undelivered()` = `GET /v1/jobs/undelivered`; `deleteRemoteResults(includingActive:)` = `DELETE /v1/results`; `deleteRemoteResult(jobId:)` = `DELETE /v1/jobs/{id}/result`. |
| `JobStore` (`Data/Generation/JobStore*.swift`) | Owns `Creation`s (SwiftData + files; the original photo is saved first, or nothing starts). `+Polling`: submit and poll with 60 s of backoff for 5xx / network, then pending ("Can't connect"); 429 `too_many_active_jobs` parks it in the local queue (`+Queue`: "Waiting… starts when one finishes", uncharged, max 10, oldest submitted with its same key when a running look finishes or on launch / foreground, cancellable), other 429s fail at once (`.busy`); 403 `consent_required` re-sends consent once. Progress between status / stage changes lives in memory (`liveProgress`); SwiftData is saved only when the status or stage changes. `+Download`: result delivery rounds (see [flows](flows.md)), the bytes saved as they are after a decode check. `+Recovery`: undelivered recovery on launch / foreground / after sign-in, and remembered deleted job ids. `+Library`: delete with Undo (+ server result), Clear all / Delete my data (+ `DELETE /v1/results`), launch clean-up, `resumePending`, `dropInProgress` (sign-out). `+Cloud`: the cloud library, used only when `AppConfig.cloudLibraryEnabled` (off). |
| `ThumbnailCache` (`Data/Creations/ThumbnailCache.swift`) | Decoded Creations thumbnails (`NSCache`, key = file path + pixel size, decoded off the main thread through `JobStore.loadThumbnail`). `CreationFiles` drops a creation's entries when its folder is deleted or moved to the trash. |
| `NetworkMonitor` (`Data/NetworkMonitor.swift`) | `NWPathMonitor`: whether the phone has a network path, so a failed delivery says "connect to save" vs "couldn't save". |
| `SavingStage`, `ResultZoom` (`Features/Generate/`) | Generating's last stage ("Saving your look…" / "Couldn't save yet" + Try again). Result: pinch to zoom (anchored at the fingers, up to 5×, springs back below 1×), one-finger pan when zoomed (the image always covers the card), double-tap 1× ↔ 2.5×; the math is in `ZoomMath` (unit-tested). |
| `Look.title(for:)`, `Creation.displayName` (`Data/`) | Display titles: an optional `titleMen` in the bundled catalog (from `tools/look_meta.json`) is shown when Men is selected; Creations use the gender saved with each creation. Ids and the backend don't change. |
| `AIConsent` (`Data/Account/AIConsent.swift`) | The AI consent: version + time in UserDefaults, `PUT/DELETE /v1/me/consent`, re-sent after `/v1/me` when the server lacks it. AI entry points call `whenGiven { … }`; RootView shows `AIConsentSheet` while a request waits. Profile → Privacy (`AIPrivacySheet`) withdraws it. |
| `CreditStore` (`Data/Purchases/CreditStore.swift`) | The balance the UI shows: server values from `/v1/me` in the live world, an optimistic spend while a job starts, a local ledger in the mock world. |
| `PurchaseStore` (`Data/Purchases/PurchaseStore.swift`) | Buy / restore through a `PurchaseService`; reconciles with `/v1/me`; raises the "Keep your credits safe" prompt for guests. |
| `BackendPurchaseService` (`Data/Backend/BackendPurchaseService.swift`) | Mock purchases on the server: packs and Starter pack → `POST /v1/dev/credits`, Plus/Gold → `POST /v1/dev/tier` (7 days). RevenueCat replaces it later. |

How a generation flows through them: a screen checks `AIConsent.whenGiven`, then calls `JobStore.start` →
before.jpg saved → `CreditStore.spend` (optimistic) → `LiveGenerationService.submit` → polling → `finishReady`
downloads after.jpg → `onJobFinished` → `BackendSession.refreshCredits`. Sign in with Apple protects credits and plan
only: Creations stay local (sign-out keeps them, drops looks still being made), and undelivered recovery brings back
the account's results of the last 3 days.

## Live vs mock

`RootView` picks the world at launch with `DebugLaunch.usesMockBackend`:

| Mock world when | Live world otherwise |
|---|---|
| The app hosts unit tests | A normal Debug or Release launch with backend config |
| `-useMockBackend` | `-screen …` plus `-liveBackend` |
| any `-screen …` launch (UI tests, screenshots) | |
| No backend config (empty URL / key) | |
| SwiftUI previews (they use the mock stores) | |

The mock world = local credit ledger + `MockGenerationService` + `MockPurchaseService` + `BackendSession(mockWith:)`
with a `MockIdentity` (`-signedIn` starts signed in). Nothing leaves the phone.

The live end-to-end test is the separate `LumoLive` scheme (see [operations.md](operations.md#testing)).
