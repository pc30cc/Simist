#!/usr/bin/env bash
# Runs the admin panel's Playwright end-to-end tests against a local stack: a fresh PostgreSQL database with
# synthetic seed data, the Go API and the built Next.js app. Exit codes: 0 ok, 1 fail, 2 usage, 3 BLOCKED.
#   ADMIN_E2E_DB_ADMIN_URL  a PostgreSQL URL whose user may CREATE DATABASE (required)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
[ -n "${ADMIN_E2E_DB_ADMIN_URL:-}" ] || { echo "ADMIN_E2E_DB_ADMIN_URL is required" >&2; exit 2; }
command -v go >/dev/null && command -v node >/dev/null && command -v psql >/dev/null || { echo "BLOCKED: go, node and psql are needed" >&2; exit 3; }
for port in 13000 18080 18081; do
  if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then echo "BLOCKED: port $port is already in use (an old server?)" >&2; exit 3; fi
done
work="$(mktemp -d)"
db="panel_e2e_$(date +%s)"
pids=()
cleanup() {
  for p in "${pids[@]:-}"; do [ -n "$p" ] && kill "$p" 2>/dev/null || true; done
  psql "$ADMIN_E2E_DB_ADMIN_URL" -qc "DROP DATABASE IF EXISTS $db WITH (FORCE)" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
psql "$ADMIN_E2E_DB_ADMIN_URL" -qc "CREATE DATABASE $db"
export DATABASE_URL="$(python3 -c 'import sys,urllib.parse as u; p=u.urlsplit(sys.argv[1]); print(u.urlunsplit(p._replace(path="/"+sys.argv[2])))' "$ADMIN_E2E_DB_ADMIN_URL" "$db")"
# TRUST_PROXY: the web server's /v1 rewrite forwards the browser's host in X-Forwarded-Host (Caddy does the same).
export APP_ENV=test COOKIE_SECURE=false TRUST_PROXY=true LISTEN_ADDR=127.0.0.1:18080 INTERNAL_LISTEN_ADDR=127.0.0.1:18081
export DATA_ENCRYPTION_KEY="$(openssl rand -base64 32)" SESSION_SECRET="$(openssl rand -base64 32)"
# A fake Resend API that e2e/settings-email.spec.ts starts on this port (never Resend itself; refused in production).
export RESEND_API_BASE=http://127.0.0.1:18089
(cd "$root/services/api" && go build -o "$work/api" ./cmd/api)
"$work/api" seed-synthetic --out "$work/logins.json"
"$work/api" serve >"$work/api.log" 2>&1 & pids+=($!)
cd "$root/apps/admin"
[ -d node_modules ] || npm ci
rm -rf .next
API_PROXY_URL=http://127.0.0.1:18080 npx next build >"$work/build.log" 2>&1 || { tail -50 "$work/build.log"; exit 1; }
rm -rf .next/standalone/.next/static .next/standalone/public && cp -r .next/static .next/standalone/.next/static && cp -r public .next/standalone/public
(cd .next/standalone && API_INTERNAL_URL=http://127.0.0.1:18080 PORT=13000 HOSTNAME=127.0.0.1 exec node server.js) >"$work/web.log" 2>&1 & pids+=($!)
for i in $(seq 1 60); do curl -fsS http://127.0.0.1:13000/login >/dev/null 2>&1 && break; sleep 1; done
for i in $(seq 1 30); do curl -fsS http://127.0.0.1:18080/health/ready >/dev/null 2>&1 && break; sleep 1; done
E2E_API_LOG="$work/api.log" E2E_LOGINS="$work/logins.json" E2E_BASE_URL=http://127.0.0.1:13000 npx playwright test --trace off "$@" || {
  echo "--- api log (tail)"; tail -20 "$work/api.log"; echo "--- web log (tail)"; tail -20 "$work/web.log"; exit 1; }
