#!/usr/bin/env bash
# Deploys the MIRA working copy on this Mac to the Oracle server. Run from anywhere:
#   deploy/deploy.sh                # code only
#   deploy/deploy.sh --env          # code, and copy server/.env (your keys) to the server too
# Each deploy goes into a new release folder; uploads and keys live in /opt/mira/shared and survive deploys.
set -euo pipefail
HOST="${MIRA_HOST:-mira-oracle}"
APP=/opt/mira
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REL="$(date +%Y%m%d-%H%M%S)"

if [ "${1:-}" = "--env" ]; then
  echo "==> copying server/.env to the server"
  scp -q "$ROOT/server/.env" "$HOST:$APP/shared/server.env"
  ssh "$HOST" "chmod 600 $APP/shared/server.env"
fi

echo "==> uploading code (release $REL)"
cd "$ROOT"
COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata -czf - \
  --exclude='./.git' --exclude='./node_modules' --exclude='*/node_modules' --exclude='./mobile' \
  --exclude='./docs' --exclude='./.claude' --exclude='./web/dist' --exclude='./server/uploads' \
  --exclude='./server/.env' --exclude='./B.jpg' --exclude='.DS_Store' --exclude='*.log' . |
  ssh "$HOST" "mkdir -p $APP/releases/$REL && tar xzf - -C $APP/releases/$REL"

echo "==> installing, building and switching over on the server"
ssh "$HOST" bash -s -- "$REL" <<'REMOTE'
set -euo pipefail
APP=/opt/mira
REL="$1"
cd "$APP/releases/$REL"
test -f "$APP/shared/server.env" || { echo "No keys on the server yet: run deploy/deploy.sh --env"; exit 1; }
ln -sfn "$APP/shared/server.env" server/.env
rm -rf server/uploads && ln -sfn "$APP/shared/uploads" server/uploads
npm ci --include=dev --no-audit --no-fund --loglevel=error
npm run build --silent >/dev/null
ln -sfn "$APP/releases/$REL" "$APP/current"
sudo systemctl restart mira
for i in $(seq 1 30); do
  if curl -fsS http://127.0.0.1:8787/api/health >/dev/null 2>&1; then break; fi
  sleep 2
done
curl -fsS http://127.0.0.1:8787/api/health && echo
# keep the newest three releases
ls -1dt "$APP"/releases/* | tail -n +4 | xargs -r rm -rf
REMOTE
echo "==> deployed $REL"
