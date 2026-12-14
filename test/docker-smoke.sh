#!/usr/bin/env bash
set -euo pipefail

repo=$(cd -- "$(dirname -- "$0")/.." && pwd)
spec=${1:?Pass the path to the Ship spec checkout}
spec=$(cd -- "$spec" && pwd)
project=$(mktemp -d "${TMPDIR:-/tmp}/ruby-ship-smoke.XXXXXX")
name=$(basename "$project" | tr '[:upper:].' '[:lower:]-')
ship() { ruby "$repo/exe/ship" -C "$project" "$@"; }
release=$project/dist/ship/integration
build_log=$(mktemp)

cleanup() {
  if [[ -f $release/docker-compose.yml ]]; then
    docker compose --project-directory "$release" -f "$release/docker-compose.yml" down -v --remove-orphans || true
  fi
  if [[ -f $project/docker-compose.generated.yml ]]; then
    ship down --volumes || true
  fi
  rm -rf -- "$project"
  rm -f -- "$build_log"
}
trap cleanup EXIT

cp "$repo"/test/fixtures/rack/* "$project"
ship init --no-interaction --name "$name" --database clickhouse --publish-production app:3000 --deploy-command 'bundle check'
node "$spec/tools/check-ship-json.mjs" "$project/ship.json"
printf 'APP_PORT=0\n' >> "$project/.env"
ship check --compose
ship up > "$build_log" 2>&1 || { cat "$build_log"; exit 1; }
cat "$build_log"
grep -q 'Building development images' "$build_log"
if grep -Eq '^#[0-9]+ ' "$build_log"; then exit 1; fi
ship run -- ruby -e 'puts "One-off command ran"' > "$build_log" 2>&1 || { cat "$build_log"; exit 1; }
grep -qx 'One-off command ran' "$build_log"
if grep -Eq '^#[0-9]+ ' "$build_log"; then cat "$build_log"; exit 1; fi
ship --verbose run -- ruby -e 'puts "Verbose one-off ran"' > "$build_log" 2>&1 || { cat "$build_log"; exit 1; }
grep -qx 'Verbose one-off ran' "$build_log"
grep -Eq '^#[0-9]+ ' "$build_log"
cat > "$project/docker-compose.override.yml" <<'YAML'
services:
  app:
    build:
      dockerfile: ship-missing-dockerfile
YAML
if ship run -- ruby -e 'puts "Unexpected command"' > "$build_log" 2>&1; then cat "$build_log"; exit 1; fi
grep -q 'ship-missing-dockerfile' "$build_log"
if grep -q 'Unexpected command' "$build_log"; then cat "$build_log"; exit 1; fi
rm "$project/docker-compose.override.yml"
ship exec app curl -fsS http://127.0.0.1:3000/ | grep -q 'Ruby Ship works'
echo 'SELECT 42' | ship db clickhouse | grep -qx 42
ship down --volumes
ship doctor --json

printf 'CLICKHOUSE_PASSWORD=ship-integration\nAPP_PORT=0\n' >> "$project/.env.production"
ship release --tag integration
node "$spec/tools/check-release.mjs" "$release"
docker load -i "$release/images/app.tar"
(cd "$release" && ./deploy-commands.sh)
docker compose --project-directory "$release" -f "$release/docker-compose.yml" up -d --wait
docker compose --project-directory "$release" -f "$release/docker-compose.yml" exec -T app ruby -rnet/http -e '
  uri = URI(ENV.fetch("CLICKHOUSE_HTTP_URL") + "/?query=SELECT%2042")
  request = Net::HTTP::Get.new(uri)
  request.basic_auth(ENV.fetch("CLICKHOUSE_USER"), ENV.fetch("CLICKHOUSE_PASSWORD"))
  response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(request) }
  abort "ClickHouse query failed" unless response.is_a?(Net::HTTPSuccess) && response.body.strip == "42"
'
