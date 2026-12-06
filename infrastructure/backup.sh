#!/usr/bin/env bash
# Logical backup of the panel database, encrypted before it touches the disk.
#   infrastructure/backup.sh /path/to/backups RECIPIENT_PUBLIC_KEY
# Uses age (https://age-encryption.org) with a public key whose private key is kept OFF this server.
# Exit codes: 0 ok, 1 fail, 2 usage, 3 BLOCKED (missing tool).
set -euo pipefail
dir="${1:-}"; recipient="${2:-}"
[ -n "$dir" ] && [ -n "$recipient" ] || { echo "usage: $0 BACKUP_DIR AGE_RECIPIENT" >&2; exit 2; }
command -v age >/dev/null || { echo "BLOCKED: install age first" >&2; exit 3; }
cd "$(dirname "$0")"
mkdir -p "$dir"
out="$dir/panel-$(date -u +%Y%m%dT%H%M%SZ).dump.age"
docker compose exec -T db pg_dump -U panel -d panel --format=custom | age -r "$recipient" > "$out"
[ -s "$out" ] || { echo "backup is empty" >&2; rm -f "$out"; exit 1; }
echo "written: $out ($(wc -c < "$out") bytes)"
# Retention: keep 30 daily files.
ls -1t "$dir"/panel-*.dump.age | tail -n +31 | xargs -r rm -f
