#!/usr/bin/env bash
set -euo pipefail

repo=$(cd -- "$(dirname -- "$0")/.." && pwd)
framework=${1:?Choose rails, hanami, sinatra, or roda}
workspace=$(mktemp -d "${TMPDIR:-/tmp}/ruby-ship-framework.XXXXXX")
project=$workspace/probe_app
name=$(basename "$workspace" | tr '[:upper:].' '[:lower:]-')
ship() { ruby "$repo/exe/ship" -C "$project" "$@"; }

cleanup() {
  if [[ -f $project/docker-compose.generated.yml ]]; then
    ship down --volumes || true
  fi
  rm -rf -- "$workspace"
}
trap cleanup EXIT

cd "$workspace"
case "$framework" in
  rails)
    gem install rails -v 8.1.4.1 --no-document
    rails new probe_app --minimal --skip-git --skip-bundle
    endpoint=/up
    ;;
  hanami)
    gem install hanami -v 3.0.3 --no-document
    hanami new probe_app --skip-db --skip-assets --skip-install --skip-mailer
    endpoint=/
    ;;
  sinatra|roda)
    mkdir "$project"
    cp "$repo/test/fixtures/rack/Gemfile" "$project"
    printf 'gem "%s"\n' "$framework" >> "$project/Gemfile"
    if [[ $framework == sinatra ]]; then
      cat > "$project/config.ru" <<'RUBY'
require "sinatra/base"
class Probe < Sinatra::Base
  get("/") { "framework probe" }
end
run Probe
RUBY
    else
      cat > "$project/config.ru" <<'RUBY'
require "roda"
class Probe < Roda
  route { |request| request.root { "framework probe" } }
end
run Probe.freeze.app
RUBY
    fi
    endpoint=/
    ;;
  *) echo "Unknown framework $framework" >&2; exit 2 ;;
esac

(cd "$project" && bundle lock)
ship init --defaults --name "$name"
ruby -rjson -e 'abort "Framework detection differs" unless JSON.parse(File.read(ARGV[0]))["framework"] == ARGV[1]' "$project/ship.json" "$framework"
printf 'APP_PORT=0\n' >> "$project/.env"
ship up
if [[ $framework == rails ]]; then ship rails db:prepare; fi
if [[ $framework == hanami ]]; then ship hanami --version; fi
ship exec app curl -fsS --output /dev/null "http://127.0.0.1:3000$endpoint"
