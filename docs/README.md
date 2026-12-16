# Lumo docs

Developer documentation for the Lumo backend and how the iOS app uses it. Everything here was written from the code,
`backend/template.yaml`, `supabase/migrations/` and the deployed staging stack (`lumo-staging`, 2026-12-16).
When a doc and the code disagree, the code wins.

## Start here (new developer)

1. [architecture.md](architecture.md): the big picture, environments and the switches that are on now.
2. [flows.md](flows.md): what happens step by step (first launch, generation, credits, sign-in, delete).
3. [ios-integration.md](ios-integration.md): how the app is configured and which classes talk to the backend.
4. [backend.md](backend.md): the Python code, every endpoint, providers, auth and errors.
5. [database.md](database.md): Supabase tables, RLS, the pooler and migrations.
6. [aws.md](aws.md): every AWS resource, S3 layout, IAM, SSM, console paths and costs.
7. [operations.md](operations.md): deploy, test, logs, common problems and the "before Gemini / before prod" lists.

## Other docs

| Doc | Covers |
|---|---|
| [environments.md](environments.md) | `.env` files, staging vs prod, who may run what |
| `../backend/README.md` | Short backend quick-start (commands) |
| `../CLAUDE.md` | Rules for working in this repo (security, staging only, build and test commands) |

## Rules that apply to every doc

- Never write secret values: keys, tokens, the DB URL, passwords, the anon key. Names only.
- Never copy look prompts, model names or reference images (from `ai-photo-editor-prompts/`, `server/catalog-build/` or
  S3 `catalog/`) except field names; refer to a prompt by look id, length and a short hash.
- Staging only. Nothing here touches prod, `.env.prod` or `/lumo/prod/*`.
