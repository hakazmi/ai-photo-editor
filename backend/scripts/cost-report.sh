#!/bin/bash
# STAGING cost report from app.jobs (read-only; prints no user ids, prompts or keys).
#   backend/scripts/cost-report.sh            last 14 days, real (gemini) jobs
#   backend/scripts/cost-report.sh 30 --all   last 30 days, all providers (fake jobs cost 0)
# Per day (UTC) and look: jobs, done / failed / blocked / expired, average seconds (created → finished, done jobs),
# average result size (width × height px, KB; the stored bytes are Gemini's, never re-encoded), total and average
# estimated cost (USD, from Gemini usageMetadata).
set -euo pipefail
cd "$(dirname "$0")/.."
DAYS="${1:-14}"; ALL="${2:-}"
[[ "$DAYS" =~ ^[0-9]+$ ]] || { echo "usage: cost-report.sh [days] [--all]"; exit 1; }
AWS_PROFILE=lumo AWS_REGION=us-east-1 STAGE=dev PYTHONPATH=src .venv/bin/python - "$DAYS" "$ALL" <<'PY'
import sys
from lumo import db

days, all_providers = int(sys.argv[1]), sys.argv[2] == "--all"
where = "created_at >= now() - make_interval(days => %s)" + ("" if all_providers else " and provider = 'gemini'")
sql = f"""
  select (created_at at time zone 'utc')::date as day, look_id,
         count(*) as jobs,
         count(*) filter (where status in ('done', 'deleted')) as done,
         count(*) filter (where status = 'failed' and coalesce(error_code, '') <> 'blocked') as failed,
         count(*) filter (where error_code = 'blocked') as blocked,
         count(*) filter (where status = 'expired') as expired,
         avg(extract(epoch from finished_at - created_at)) filter (where status in ('done', 'deleted', 'expired')) as secs,
         avg(result_width) as w, avg(result_height) as h, avg(result_bytes) as bytes,
         coalesce(sum(est_cost_usd), 0) as cost,
         avg(est_cost_usd) filter (where est_cost_usd > 0) as avg_cost
  from app.jobs where {where}
  group by 1, 2 order by 1 desc, 2"""
with db.conn().cursor() as cur:
    cur.execute(sql, (days,))
    rows = cur.fetchall()
scope = "all providers" if all_providers else "real (gemini) jobs"
print(f"Cost report, last {days} day(s), {scope}")
if not rows:
    print("  no jobs")
    sys.exit(0)
print(f"{'day':<10} {'look':<20} {'jobs':>4} {'done':>4} {'fail':>4} {'blck':>4} {'expd':>4} {'avg s':>6} "
      f"{'avg size':>11} {'avg KB':>7} {'total $':>8} {'avg $':>7}")
totals = {}
for r in rows:
    secs = f"{r['secs']:.1f}" if r["secs"] is not None else "-"
    avg = f"{r['avg_cost']:.4f}" if r["avg_cost"] is not None else "-"
    size = f"{int(r['w'])}×{int(r['h'])}" if r["w"] is not None else "-"
    kb = f"{int(r['bytes']) // 1024}" if r["bytes"] is not None else "-"
    print(f"{r['day']!s:<10} {r['look_id'][:20]:<20} {r['jobs']:>4} {r['done']:>4} {r['failed']:>4} {r['blocked']:>4} "
          f"{r['expired']:>4} {secs:>6} {size:>11} {kb:>7} {float(r['cost']):>8.4f} {avg:>7}")
    t = totals.setdefault(r["day"], [0, 0.0])
    t[0] += r["jobs"]; t[1] += float(r["cost"])
print("per day:", ", ".join(f"{d}: {n} jobs ${c:.4f}" for d, (n, c) in totals.items()))
PY
