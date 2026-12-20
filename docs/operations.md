# Operations

Day-to-day work on the staging backend. Every AWS command uses `--profile lumo --region us-east-1`.

## Deploy

```bash
backend/scripts/deploy.sh
```

What it does, step by step:

1. Reads the public `SUPABASE_URL` from `.env.staging` (never `.env.prod`) and checks its format.
2. Packs `backend/.build/app/`: a copy of `src/lumo` only. The look catalog is NOT packed (it's in S3 `catalog/`);
   the script refuses to deploy if look data appears in the package. `.build/` is git-ignored. (Formerly the looks data
   deployed artifact.
3. Builds for Linux arm64: `sam build --use-container` when Docker is running (cached, parallel); without Docker,
   `pip install --platform manylinux2014_aarch64` wheels, then `sam build`.
4. `sam deploy` to stack `lumo-staging` with `Stage=dev ImageProviderMode=fake TestMode=true StarterTestCredits=100
   MaxActiveJobsPerUser=0 CloudLibraryEnabled=false CleanupDryRun=true SupabaseUrl=…` (Apple ids and the cleanup
   days use the template defaults). SAM uploads the code to the
   `aws-sam-cli-managed-default` bucket, CloudFormation updates the stack (no changeset confirmation).
5. Prints the stack status and the Function URL.

It always deploys `fake`. A Gemini deploy is a separate, manual command, allowed only after "green signal for Gemini".
A deploy usually takes a few minutes (the Docker build is the slow part; a warm cache is much faster).

**If a deploy fails:** CloudFormation rolls the stack back to the last good state by itself. Check *CloudFormation →
lumo-staging → Events* for the first `FAILED` line.

**Roll back a bad release** (with a clean working tree): check out the previous good commit and deploy again:

```bash
git checkout <good-commit> -- backend/ && backend/scripts/deploy.sh && git checkout HEAD -- backend/
```

The look catalog is separate from code: roll it back with `catalog/previous.json` (see "Look catalog" below). If a migration was
applied, it is not undone: write a new migration that reverses it.

## Testing

| Command | What it checks | Touches |
|---|---|---|
| `backend/scripts/test.sh` | Unit tests (70): credit math, JWT verification, API layer, jobs + worker + sweeper, library on/off, merge/delete, Apple (mocked), retention, consent, daily cleanup, the Gemini guard. | Local Docker Postgres (port 55432) and in-memory S3/SQS fakes. No AWS, Supabase, Gemini or Apple. |
| `backend/scripts/test.sh --staging` | + `tests/integration` against the staging DB. | Staging DB (throwaway users, cleaned up). |
| `backend/scripts/smoke.sh` | 23 end-to-end steps against the deployed Function URL (below). | Staging stack + Supabase; creates and deletes its own users. |
| `backend/scripts/smoke-real.sh` | One real Gemini call. | **Never run before "green signal for Gemini".** It refuses unless `LUMO_GEMINI_GREEN_SIGNAL=yes`. |
| Xcode scheme `LumoLive` (target `LumoLiveTests`) | The app's live end-to-end test against staging (fake provider); creates and deletes guests. Not part of the `Lumo` scheme. | Staging. |

### The 23 smoke steps

1. `GET /v1/health` is ok.
2. A fresh anonymous guest has 100 credits, `is_guest`, and no AI consent.
3. A job without consent → 403 `consent_required`, nothing spent. (Then `PUT /v1/me/consent`.)
4. Upload a photo with GPS EXIF → job done, the result has no EXIF/GPS.
5. The input photo is gone from S3 as soon as the job ended.
6. `GET /v1/jobs/undelivered` returns the finished job with a fresh URL.
7. The same idempotency key returns the same job with no extra charge.
8. Cloud library off → `GET /v1/creations` 404 `feature_disabled`.
9. With 0 credits a new job → 402 `insufficient_credits`.
10. Forced `fail` → job failed `provider_failed`, refunded, input deleted.
11. Forced `blocked` → job failed `blocked`, refunded, input deleted.
12. Dev tier gold → `/v1/me` shows 10 daily credits.
13. A job spends a daily credit first.
14. Another user can't read the job (404).
15. Result object removed (as the 3-day rule would) → `GET /v1/jobs/{id}` says `expired`, no refund.
16. `DELETE /v1/jobs/{id}/result` → the object is gone and the job isn't undelivered.
17. `DELETE /v1/results` → the user's results and inputs are gone; nothing undelivered.
18. Guest → signed-in keeps the same user id. (The smoke test makes the user signed-in by SQL with an email and
    password, then a password sign-in. Not Apple, which can't be scripted.)
19. `POST /v1/account/linked` succeeds and promotes nothing (library off); no `library/` objects.
20. Merging a guest with 40 credits moves them once and deletes the guest; a repeat does nothing.
21. `DELETE /v1/account` leaves no S3 objects or DB rows.
22. All smoke users are cleaned up.
23. The DLQ is empty.

### Cleanup by hand (dry run)

```bash
F=$(aws cloudformation describe-stacks --stack-name lumo-staging --profile lumo --region us-east-1 \
  --query 'Stacks[0].Outputs[?OutputKey==`CleanupFunctionName`].OutputValue' --output text)
aws lambda invoke --function-name "$F" --payload '{}' --cli-binary-format raw-in-base64-out out.json \
  --profile lumo --region us-east-1 && cat out.json
```

It returns (and logs) counts only: `jobs`, `guests`, `users` it would delete, `kept_paying_guests`,
`kept_paying_users`. With `CleanupDryRun=true` nothing is deleted.

## Look catalog

```bash
backend/.venv/bin/python scripts/catalog/build_catalog.py report   # validation table (prompts by length + hash only)
scripts/catalog/sync_catalog.sh                                     # validate → build → upload to S3 catalog/
```

- Source: `ai-photo-editor-prompts/filters|templates/<folder>/` (git-ignored; never rename folders: ids come from
  `scripts/catalog/look_ids.json`). Model labels normalise to `gemini-nano-banana-2.1` / `gemini-nano-banana-3`;
  anything else is an error. Reference images whose names don't say the gender are "unclear" until recorded in
  `scripts/catalog/reference_overrides.json`.
- Output: `catalog/index.json` (API), `catalog/catalog.json` (worker), `catalog/references/<sha256>.jpg` (re-encoded
  JPEG ≤ 2048 px, no metadata), `catalog/previous.json` + `previous-index.json` (the catalog before this sync).
- The Lambdas reload it within 5 minutes (cache). Roll back by copying `previous*.json` over the live files.
- `catalog/` has no lifecycle rule and is never touched by retention, Delete account or the daily cleanup.

## Logs

Console: **CloudWatch → Log groups** (us-east-1) → `/aws/lambda/lumo-dev-api`, `/aws/lambda/lumo-dev-worker`,
`/aws/lambda/lumo-dev-sweeper` (14-day retention).

```bash
aws logs tail /aws/lambda/lumo-dev-api     --since 1h --follow --profile lumo --region us-east-1
aws logs tail /aws/lambda/lumo-dev-worker  --since 1h --follow --profile lumo --region us-east-1
aws logs tail /aws/lambda/lumo-dev-sweeper --since 2h          --profile lumo --region us-east-1
aws logs tail /aws/lambda/lumo-dev-cleanup --since 2d          --profile lumo --region us-east-1
```

The worker writes one JSON line per job: `{"event": "job", "job_id", "look_id", "provider", "duration_ms",
"outcome"}` (`done`, `failed:<code>`, `retry:<error type>`, `skipped`). The sweeper writes `{"event": "sweep",
"stuck", "failed"}`. Logs never hold prompts, keys, tokens or image data.

Find one job:

```bash
aws logs filter-log-events --log-group-name /aws/lambda/lumo-dev-worker \
  --filter-pattern '"<job_id>"' --start-time $(( ($(date +%s) - 86400) * 1000 )) \
  --query 'events[].message' --output text --profile lumo --region us-east-1
```

Then, in the staging DB (SQL editor): `select status, error_code, attempts, refunded, created_at, updated_at from
app.jobs where id = '<job_id>';`

## Common problems

| Problem | Likely cause | Fix |
|---|---|---|
| Job stuck in queued/processing | Worker crashed or timed out; message waiting for its 720 s retry; throttled by the concurrency quota | Look for the job id in the worker log. The sweeper fails + refunds it within ~25 min (15 min stale + up to 10 min until the next run). |
| Result "expired" | The result object was removed (3-day lifecycle) before the phone downloaded it | Expected after 3 days; no refund. |
| A result is missing on a new phone | Undelivered recovery only lists done jobs of the last 3 days whose result still exists | Open the app (launch / foreground runs it); after 3 days it's gone. |
| 403 `consent_required` | The profile has no AI consent (a new guest, or withdrawn) | The app re-sends its stored consent; for curl tests: `PUT /v1/me/consent {"version": 1}`. |
| Credits not refunded | The job isn't failed yet (still retrying), or the app shows its local balance | `select refunded from app.jobs …` and look for `refund:<job>` in `app.credit_ledger`. The app takes the server balance on the next `/v1/me` (launch, foreground, after a job). Refunds can't run twice. |
| How many sessions were replaced | The app replaced a Supabase session that was permanently invalid | CloudWatch Logs Insights on `/aws/lambda/lumo-dev-api`: `filter event = "session_replaced" \| stats count() by reason`. |
| 401 from the API | Expired token (`token_expired`); the stack's `SupabaseUrl` doesn't match the token's issuer; the token comes from another project | Let the SDK refresh (the app does). Check `SupabaseUrl` in the stack parameters vs `.env.staging`. |
| 402 `insufficient_credits` | Balance too low | Expected. In staging: `POST /v1/dev/credits` (TestMode) or buy a mock pack in the app. |
| DLQ has messages | A worker failed 3 times without handling it (crash, timeout, OOM) | Read the worker logs for those job ids. The jobs themselves are failed + refunded by the sweeper. After fixing, purge the DLQ in the SQS console (the messages only hold job ids). |
| Supabase 522 / DB connect errors (`could not connect to <host>:6543 (…)`) | The staging project is paused (free projects pause when idle) or overloaded | Restore / check the project in the Supabase dashboard, then retry. The error never shows the URL. |
| Deploy fails | Docker not running (falls back to pip; slower), `SUPABASE_URL` missing in `.env.staging`, a CloudFormation error | Read deploy.sh's message; for CloudFormation, the stack's *Events* tab. A stack in `UPDATE_ROLLBACK_COMPLETE` can be deployed again. |
| `ReservedConcurrentExecutions` rejected | The account limit is 10 | Keep the SQS `MaximumConcurrency` cap until the quota increase (see aws.md). |

## Gemini on staging (since 2026-12-16)

Green signal for staging only; prod needs Haider's separate go. Claude Code makes no generation calls itself.

```bash
backend/scripts/deploy.sh --gemini        # real Gemini, with the caps (new guests 0 credits, 3 active, 150/day)
backend/scripts/deploy.sh                 # ROLLBACK: back to the fake provider
backend/scripts/smoke.sh --no-jobs        # checks that create no job (safe in gemini mode)
backend/scripts/cost-report.sh [days] [--all]
aws logs tail /aws/lambda/lumo-dev-worker --follow --format short --profile lumo --region us-east-1
AWS_PROFILE=lumo AWS_REGION=us-east-1 PYTHONPATH=src .venv/bin/python scripts/dev_credits.py <user_id> --add 100   # (in backend/)
```

- The dev allowlist (SSM `/lumo/dev/dev_user_ids`) is the only way to get test credits or tiers; add a tester with
  `scripts/putsecret.sh dev_user_ids` (comma-separated ids) and redeploy (the API caches it per container).
- The full `smoke.sh` creates jobs and uses dev endpoints with throwaway users: run it only on the fake stack, with
  its users allowed (or before the allowlist existed).
- Watch: worker log lines `{"event": "job", ..., "outcome"}` (`done`, `failed:blocked`, `retry:…`), the DLQ, and
  `cost-report.sh` (daily totals vs the $7.50 cap).

## Before prod

Not done yet:

- [ ] Create the prod stack on purpose: allow a prod `Stage` in `template.yaml`, lift the `STAGE != "dev"` guard in
      `config.py`, use `/lumo/prod/*` (owner creates the secrets).
- [ ] `StarterTestCredits=0` (or a deliberate small number).
- [ ] `TestMode=false`: `/v1/dev/*` returns 404 and the `test_outcome` hook is off. Consider removing the dev
      endpoints entirely.
- [ ] Real payments: RevenueCat in the app (replaces `BackendPurchaseService`), a webhook endpoint on the server.
- [ ] App Check / App Attest enforced in `auth.user_from_header`.
- [ ] `MaxActiveJobsPerUser` above 0 and a prod `GlobalDailyJobCap`.
- [ ] `CleanupDryRun=false` after checking a few dry-run counts.
- [ ] `lumo.syarix.com` serves /privacy, /terms and /support (`website/`, Vercel project lumo-site; DNS CNAME `lumo`).
- [ ] Lambda concurrency quota raised; reserved concurrency for the worker if wanted.
- [ ] Prod Supabase project: anonymous sign-ins, Apple provider (`com.syarix.lumo`), manual linking, asymmetric JWT
      keys; migrations run by Haider.
- [ ] Prod Sign in with Apple key in `/lumo/prod/apple_siwa_private_key`.
- [ ] Alarms: DLQ not empty, worker errors, API 5xx; budgets for the prod account.
- [ ] `LUMO_API_URL`, `SUPABASE_URL`, `SUPABASE_ANON_KEY` for prod in `.env.prod` (the owner fills it; Release builds
      fail without them).
