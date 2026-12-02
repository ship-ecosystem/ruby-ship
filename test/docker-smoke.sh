#!/usr/bin/env bash
set -euo pipefail

repo=$(cd -- "$(dirname -- "$0")/.." && pwd)
spec=${1:?Pass the path to the Ship spec checkout}
spec=$(cd -- "$spec" && pwd)
project=$(mktemp -d "${TMPDIR:-/tmp}/ruby-ship-smoke.XXXXXX")
name=$(basename "$project" | tr '[:upper:].' '[:lower:]-')
ship() { ruby "$repo/exe/ship" -C "$project" "$@"; }
release=$project/dist/ship/integration

cleanup() {
  if [[ -f $release/docker-compose.yml ]]; then
    docker compose --project-directory "$release" -f "$release/docker-compose.yml" down -v --remove-orphans || true
  fi
  if [[ -f $project/docker-compose.generated.yml ]]; then
    ship down --volumes || true
  fi
  rm -rf -- "$project"
}
trap cleanup EXIT

cp "$repo"/test/fixtures/rack/* "$project"
ship init --no-interaction --name "$name" --analytics clickhouse --publish-ports --deploy-command 'bundle check'
node "$spec/tools/check-ship-json.mjs" "$project/ship.json"
printf 'APP_PORT=0\n' >> "$project/.env"
ship check --compose
ship up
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
