# AWS

Everything is in **us-east-1**, AWS CLI profile **`lumo`**, one CloudFormation stack: **`lumo-staging`** (built with
SAM from `backend/template.yaml`). Pass `--profile lumo --region us-east-1` (or set `AWS_PROFILE` / `AWS_REGION`)
on every command.

## Resources

Deployed names as of 2026-12-16 (CloudFormation adds the random suffixes; they change only if a resource is
replaced).

| Logical id | Type | Deployed name | Settings | Why it exists |
|---|---|---|---|---|
| `ApiFunction` | Lambda | `lumo-staging-ApiFunction-jVEhC3a258sY` | python3.12, arm64, 512 MB, 15 s, handler `lumo.handlers.api` | All HTTP endpoints. |
| `ApiFunctionUrl` | Lambda Function URL | host `wk6zksf4zw2awc477urrsc6xta0jykyy.lambda-url.us-east-1.on.aws` | AuthType `NONE`, buffered, no CORS | Public HTTPS entry point. Auth is the Supabase JWT, checked in code (no API Gateway needed). |
| `WorkerFunction` | Lambda | `lumo-staging-WorkerFunction-Hn4qXAGBPeKI` | 1024 MB, 120 s, handler `lumo.handlers.worker` | Runs one generation per message. More memory = faster Pillow work. |
| `WorkerFunctionJobs` | SQS event source mapping | (uuid) | batch size 1, `MaximumConcurrency` 5 | Feeds the worker; caps parallel workers at 5. |
| `SweeperFunction` | Lambda | `lumo-staging-SweeperFunction-DLgCbsK8Qr3v` | 256 MB, 60 s, handler `lumo.handlers.sweeper` | Fails + refunds stuck jobs. |
| `SweeperFunctionEvery10Minutes` | EventBridge rule | `lumo-staging-SweeperFunctionEvery10Minutes-JfQlzYijN3YX` | `rate(10 minutes)` | Runs the sweeper. |
| `CleanupFunction` | Lambda | `lumo-staging-CleanupFunction-vUXNzcfkQ8m6` | 256 MB, 300 s, handler `lumo.handlers.cleanup` | Daily cleanup: old job records, inactive accounts (dry run on staging). |
| `CleanupFunctionDaily` | EventBridge rule | `lumo-staging-CleanupFunctionDaily-zvrdoP5LrLa7` | `cron(0 3 * * ? *)` (03:00 UTC) | Runs the cleanup. |
| `JobsQueue` | SQS | `lumo-staging-JobsQueue-lInLxJumjKEc` | visibility timeout 720 s, SSE on, redrive to the DLQ after `maxReceiveCount` 3 | Decouples the API from slow generations; gives retries. 720 s = 6 × the worker timeout (AWS guidance for Lambda triggers). |
| `JobsDLQ` | SQS | `lumo-staging-JobsDLQ-ueBenl8DT9Vk` | retention 14 days, SSE on | Messages whose worker crashed or timed out 3 times. Should stay empty. |
| `MediaBucket` | S3 | `lumo-staging-mediabucket-aoykyz110u9q` | SSE-S3 (AES256), all public access blocked, bucket-owner-enforced, lifecycle `inputs/` 3 days, `results/` 3 days | Photos (until the job ends) and results (3 days). |
| `MediaBucketTlsOnly` | Bucket policy | (same bucket) | denies any request without TLS | Plain HTTP never works. |
| `ApiLogs` / `WorkerLogs` / `SweeperLogs` / `CleanupLogs` | Log groups | `/aws/lambda/lumo-dev-api`, `-worker`, `-sweeper`, `-cleanup` | 14-day retention | Fixed names, so they're easy to find (they use the stage `dev`, not the stack name). |
| `*Role` | IAM roles | `lumo-staging-ApiFunctionRole-…`, `…WorkerFunctionRole-…`, `…SweeperFunctionRole-…` | see IAM below | One role per function. |
| `ApiFunctionURLInvokeAllowPublicAccess`, `ApiFunctionUrlPublicPermissions`, `SweeperFunctionEvery10MinutesPermission` | Lambda permissions | | | Let the Function URL and EventBridge invoke the functions. |

Every function gets the same environment variables: `STAGE`, `IMAGE_PROVIDER_MODE`, `TEST_MODE`,
`STARTER_TEST_CREDITS`, `MAX_ACTIVE_JOBS_PER_USER`, `SUPABASE_URL`, `BUCKET`, `QUEUE_URL`, `MAX_RECEIVE_COUNT`,
`APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_CLIENT_ID`, `CLOUD_LIBRARY_ENABLED`, `JOB_RETENTION_DAYS`,
`GUEST_INACTIVE_DAYS`, `USER_INACTIVE_DAYS`, `CLEANUP_DRY_RUN`. None of them is a secret.

Stack outputs: `FunctionUrl`, `BucketName`, `QueueUrl`, `DLQUrl`, `ApiFunctionName`, `WorkerFunctionName`,
`SweeperFunctionName`, `CleanupFunctionName`.

### The `aws-sam-cli-managed-default` stack

`sam deploy --resolve-s3` creates (once per account and region) a separate stack named `aws-sam-cli-managed-default`
with one S3 bucket (`aws-sam-cli-managed-default-samclisourcebucket-…`). SAM uploads the zipped Lambda code and the
processed template there before each deploy. It isn't app data. Its zips contain the packed looks data, so treat it
as private and never make it public.

## S3 layout

```
inputs/<user_id>/<uuid>.jpg          uploaded photos       deleted by the worker when the job ends; 3-day rule as backup
results/<user_id>/<job_id>.jpg       generated results     3 days (lifecycle); never deleted on download
library/<user_id>/…                  cloud library         OFF (CloudLibraryEnabled=false): nothing written; no rule
catalog/index.json                   looks: ids, kinds, genders, cost       kept (no rule); the API may read it
catalog/catalog.json, previous.json  + model ids, prompts, reference keys  kept; WORKER ONLY (bucket policy denies others)
catalog/references/<sha256>.jpg      reference images                      kept; worker only
```

The catalog is uploaded by `scripts/catalog/sync_catalog.sh` (the owner's AWS profile). No Lambda can write it
(bucket policy `CatalogReadOnlyForLambdas`), and only the worker can read prompts and references
(`CatalogContentWorkerOnly`); checked with `aws iam simulate-principal-policy`. `catalog/` is excluded from every
retention rule and from Delete account / the daily cleanup.

Early deletes: `DELETE /v1/jobs/{id}/result` (one creation deleted on the phone) and `DELETE /v1/results` (Clear all,
Delete my data) remove a user's objects at once; Delete account removes all three prefixes.

- **Why user-id folders:** an upload key must start with `inputs/<caller>/` (checked in `jobs.check_upload`), so one
  user can't use another user's photo, and Delete account removes everything with three prefix deletes.
- **Why these times:** inputs are only needed while the job runs. Results are kept 3 days so they reach the phone
  after a reinstall, a new phone or a few offline days (the consent screen says so). A done job whose result is gone
  becomes `expired`. Lifecycle rules run about once a day, so an object can live a little longer than 3 days.
- Presigned PUT URLs last 5 minutes, GET URLs 1 hour.

## IAM

| Role | Allowed |
|---|---|
| API | `ssm:GetParameter` on `/lumo/dev/*`; `s3:GetObject` on `inputs/*`, `results/*`, `library/*` and **only `catalog/index.json`**; `PutObject` on `inputs/*`, `library/*`; `DeleteObject` on `inputs/*`, `results/*`, `library/*`; `ListBucket`; `sqs:SendMessage` on JobsQueue. Plus Logs. |
| Worker | `ssm:GetParameter` on `/lumo/dev/*`; `s3:GetObject` on `inputs/*`, `results/*` and **`catalog/*`** (prompts, models, references: read-only); `PutObject` on `results/*`, `library/*`; `DeleteObject` on `inputs/*`, `results/*`; `ListBucket`. Plus the SQS poller permissions SAM adds, and Logs. |
| Sweeper | `ssm:GetParameter` on `/lumo/dev/*`; `s3:DeleteObject` on `inputs/*`. Plus Logs. |
| Cleanup | `ssm:GetParameter` on `/lumo/dev/*`; `s3:DeleteObject` on `inputs/*`, `results/*`, `library/*`; `ListBucket`. Plus Logs. |

The bucket policy adds two explicit denies: `CatalogContentWorkerOnly` (API, sweeper and cleanup can never read
`catalog/catalog.json`, `previous.json` or `references/*`) and `CatalogReadOnlyForLambdas` (no Lambda can write or
delete under `catalog/`). `ListBucket` stays unconditioned so a missing object is a 404 (the `expired` check needs it).

No role can read `/lumo/prod/*`.

## SSM Parameter Store

All SecureString, under `/lumo/dev/`. Read with decryption by `config.secret(name)`, once per warm container.

| Name | What it is | Read by |
|---|---|---|
| `/lumo/dev/supabase_db_url` | Staging Postgres URL (transaction pooler, port 6543) | API, worker, sweeper (`db.py`); `scripts/migrate.py`, `smoke.py` |
| `/lumo/dev/apple_siwa_private_key` | Sign in with Apple `.p8` key (multi-line) | API (`apple.py`: code exchange on `/v1/account/apple`, revoke on `DELETE /v1/account`); Cleanup (revoke when deleting an inactive account) |
| `/lumo/dev/gemini_api_key` | Gemini API key | Worker, only in `gemini` mode (`providers/gemini.py`); `smoke-real.sh` |
| `/lumo/dev/dev_user_ids` | Comma-separated user ids allowed to use `/v1/dev/*` (currently one: Haider's Apple account) | API (`config.dev_user_ids`; cached per container) |

Not present (code can read it, but it's off): `supabase_jwt_secret` (only with `LEGACY_JWT_SECRET=true`).

Adding or changing one (the owner creates and rotates secrets) with the `putsecret` helper. It reads the value
silently, writes `/lumo/dev/<name>` as SecureString (profile `lumo`, us-east-1) and never echoes it:

```bash
scripts/putsecret.sh gemini_api_key                                      # type / paste at the hidden prompt
scripts/putsecret.sh apple_siwa_private_key --file ~/keys/AuthKey_XXXXXXXXXX.p8   # multi-line value from a file
```

Without the helper, the equivalent for a multi-line key is
`aws ssm put-parameter --name /lumo/dev/<name> --type SecureString --value file:///path/to/key.p8 --overwrite --profile lumo --region us-east-1`.
Prod secrets (`/lumo/prod/*`) are created by the owner by hand, never with this helper.

Lambdas cache secrets per container: after changing one, redeploy (or wait for new containers) to pick it up.

List names (never values): `aws ssm get-parameters-by-path --path /lumo/dev --no-with-decryption --query 'Parameters[].Name' --profile lumo --region us-east-1`.

## Where to look in the console

Switch the region to **US East (N. Virginia) us-east-1** first; nothing shows in other regions.

| Thing | Console path |
|---|---|
| The stack, its resources, events, outputs | CloudFormation → Stacks → `lumo-staging` |
| Functions, config, Function URL, monitoring | Lambda → Functions → `lumo-staging-…` |
| Queue depth, DLQ messages | SQS → Queues → `lumo-staging-JobsQueue-…` / `lumo-staging-JobsDLQ-…` |
| Photos and results | S3 → Buckets → `lumo-staging-mediabucket-…` |
| Logs | CloudWatch → Log groups → `/aws/lambda/lumo-dev-api`, `-worker`, `-sweeper` |
| Sweeper / cleanup schedules | EventBridge → Rules → `lumo-staging-SweeperFunctionEvery10Minutes-…`, `lumo-staging-CleanupFunctionDaily-…` |
| Secrets (names) | Systems Manager → Parameter Store → `/lumo/dev/` |
| Budget and alerts | Billing and Cost Management → Budgets / Cost Anomaly Detection |

## Costs

At testing volume (a few hundred jobs a month, fake provider) the stack costs close to nothing:

| Item | What costs money | Rough monthly at testing volume |
|---|---|---|
| Lambda | requests + GB-seconds (worker ~3 s × 1 GB per job) | $0 (inside the free tier) |
| SQS | requests (the trigger long-polls continuously) | $0 (free tier: 1M requests) |
| S3 | storage (inputs deleted at once, results after 3 days, so it stays tiny), requests | < $0.10 |
| CloudWatch Logs | ingestion + 14-day storage | < $0.50 |
| SSM | standard parameters | $0 |
| EventBridge | scheduled rule | $0 |
| Supabase | the staging project's plan | not an AWS cost |

The real cost will be the image provider once Gemini is on (per image) and, later, prod traffic.
A **$20 monthly budget** with an alert and a **cost anomaly alert** are set up for the account.
TODO: confirm the budget and anomaly monitor names and recipients in the console (not checked for this doc).

## Known limits

- **Lambda concurrency quota:** the account limit is **10** concurrent executions (checked 2026-12-16; an increase
  has been requested). AWS keeps 10 unreserved at all times, so with a limit of 10 no function can have reserved
  concurrency. That's why the worker is capped with the SQS trigger's `MaximumConcurrency: 5` instead of
  `ReservedConcurrentExecutions: 5` (which needs a limit above 15). Switch back after the increase if you want a hard
  reservation.
- All four functions share those 10. A burst of API calls plus 5 workers can throttle; Lambda retries SQS
  deliveries, and the app retries API calls.
