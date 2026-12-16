# Environments

Lumo has two backend environments: **staging** (development and tests) and **prod** (the App Store app).

## Files

| File | Committed | What it holds |
|---|---|---|
| `.env.example` | yes | Variable names only, no values. Copy it to make the real files. |
| `.env.staging` | **no** (git-ignored) | Staging values. |
| `.env.prod` | **no** (git-ignored) | Prod app values (URL + anon key + API URL, project ref). No server secrets. |
| `local.xcconfig` | no | `SUPABASE_ENV = staging` — which env Debug builds use. Created by the script if missing. |
| `Config/Supabase.xcconfig` | yes | Picks the env per build configuration. |
| `Config/Supabase.generated.xcconfig` | no | Written by `scripts/gen-config.sh`: URL + anon key per env. |
| `.claude/settings.json` | yes | Stops Claude Code from reading `.env.prod*` / `.env.production*`. |

## Variables

| Variable | Used by | Notes |
|---|---|---|
| `SUPABASE_ACCESS_TOKEN` | Supabase CLI / Management API | A scoped token in `.env.staging` may be used for staging CLI and Management API calls. **Never run plain `supabase login`.** Never print it. |
| `SUPABASE_PROJECT_REF` | Supabase CLI | The project id. |
| `SUPABASE_DB_PASSWORD` | Supabase CLI (`db push`, `link`) | |
| `SUPABASE_URL` | **App** (Debug/Release builds) | Public, ships in the app. |
| `SUPABASE_ANON_KEY` | **App** | Public, ships in the app (row-level security protects data). |
| `LUMO_API_URL` | **App** | Public: the backend's Function URL (stack output `FunctionUrl`). Release builds need it in `.env.prod`. |
| `SUPABASE_DB_URL` | Server / tests | Transaction pooler connection string, port 6543. |

**No service role key anywhere** (not in files, not in the app, not in the backend): the backend reaches the
database with the DB URL from SSM, and the app only has the anon key.

Prod database secrets are **not** in files: they live in AWS SSM under `/lumo/prod/` (the owner creates them).
Staging secrets for deployed services live under `/lumo/dev/`; write them with `scripts/putsecret.sh <name>`
(see [aws.md](aws.md#ssm-parameter-store)).

## How the app gets its config

`scripts/gen-config.sh` reads only `SUPABASE_URL`, `SUPABASE_ANON_KEY` and `LUMO_API_URL` from `.env.<env>` and writes
`Config/Supabase.generated.xcconfig`. It runs on `xcodegen generate`, before every build (scheme pre-action) and
as the first build phase (`--check`).

- **Debug** uses `SUPABASE_ENV` from `local.xcconfig` (default `staging`).
- **Release** always uses prod. The build fails with a clear message if `.env.prod` lacks the two values.
- The values reach the app as Info.plist keys `SupabaseURL` / `SupabaseAnonKey` → `AppConfig.supabaseURL` /
  `AppConfig.supabaseAnonKey`. Without the files both are empty and the app uses its mock services.
- `LUMO_ENV_DIR=<folder>` reads the `.env` files from another folder (e.g. a build test with fake values).

## Who runs what

| Task | Who |
|---|---|
| App development, tests, migrations against **staging** | Claude Code or the owner |
| Writing a migration for prod | Claude Code writes the migration file only |
| Running migrations / any command against the **prod** database | The owner only |
| Creating/rotating secrets in AWS SSM: `/lumo/dev` (`scripts/putsecret.sh`), `/lumo/prod` (by hand) | The owner |
| Release / archive builds (read `.env.prod`'s public values) | The owner |
