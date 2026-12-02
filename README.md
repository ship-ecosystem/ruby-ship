# Ruby Ship

[![Ruby Ship CI](https://github.com/ship-ecosystem/ruby-ship/actions/workflows/ci.yml/badge.svg?branch=main&event=push)](https://github.com/ship-ecosystem/ruby-ship/actions/workflows/ci.yml)

Set up a Docker development environment for a Ruby app and export production
releases that follow the shared [Ship specification](https://github.com/ship-ecosystem/spec).

## Quick start

Ruby Ship requires Ruby 3.3 or later on the host and Docker Engine with the
Compose plugin. The app needs a `Gemfile`, a `Gemfile.lock`, and a `config.ru`.

Build and install the gem from this repository:

```sh
git clone https://github.com/ship-ecosystem/ruby-ship.git
cd ruby-ship
gem build ruby-ship.gemspec
gem install --user-install ruby-ship-0.1.0.gem
export PATH="$(ruby -rrubygems -e 'print Gem.user_dir')/bin:$PATH"
```

Then, from your app directory:

```sh
ship init
ship up
ship logs --follow
```

All Ship packages use the `ship` executable name. If you have another Ship
package installed, run `ruby /path/to/ruby-ship/exe/ship init` from your app
directory to select Ruby Ship explicitly.

Use the arrow keys and Enter in the setup dialog. Press Space to toggle service
categories and published ports, Ctrl+U to go back, or Ctrl+C to cancel.
Optional text fields can be left blank. `ship init --defaults` uses the app's
detected settings and any flags you provide.

Use **Processes to run** to enable a suggested worker or add a custom worker,
scheduler, or HTTP service. An HTTP process can declare a container port,
health check, and public URL setting. Use **Deploy commands** for jobs that
run once per release, such as database migrations.

Choose host ports separately for development and production. Development
binds to localhost. Production ports may be public, so leave them clear
when a reverse proxy reaches the app over the Docker network. Enter `0` for
an automatically assigned host port. Ship saves the selections in
`ship.json` and the chosen host port numbers in the matching environment file.

Image builds show a brief progress display and print the full log on failure.
Use `ship --verbose up` or `ship --verbose run ...` to stream the build log.

## Ruby frameworks and runtimes

| Framework | Development entry point | Production |
| --- | --- | --- |
| Ruby on Rails | `bin/rails server` with Puma | Puma or Puma with Thruster |
| Hanami | `hanami server` | Puma with `config.ru` |
| Sinatra, Roda, Generic Rack | Puma with `config.ru` | Puma with `config.ru` |

Falcon is available for Rack apps that have `falcon` in their bundle. Ship keeps
an exact Ruby version from `.ruby-version` or the lockfile. Without an exact
version, it uses the package's patched release for the selected branch. It
installs the Bundler version recorded in `Gemfile.lock`. Include the deployment
platform in the lockfile if it's absent, for example
`bundle lock --add-platform x86_64-linux aarch64-linux`.

`ship bundle`, `ship ruby`, `ship rake`, `ship rails`, and `ship hanami` run
commands under the app's bundle. Run `ship rails db:prepare` to initialize a Rails
database in development. For production, use
`ship init --deploy-command 'bundle exec rails db:prepare'` to attach the
database preparation to each deploy.

## Services

| Group | Providers |
| --- | --- |
| Database | PostgreSQL, MySQL, MariaDB, MongoDB, SQL Server, SQLite, ClickHouse |
| Cache | Redis, Valkey, Memcached |
| Message broker | RabbitMQ |
| Local mail | Mailpit |
| Search | Meilisearch, Elasticsearch, Typesense |
| Object storage | Garage, SeaweedFS, RustFS, Silo |
| Real-time messaging | Centrifugo, Mercure, AnyCable for Rails |
| Browser testing | Selenium, Playwright, Cypress |
| Frontend tooling | Node.js with npm, pnpm, Yarn, or Bun |

SQLite uses a named volume at `/app/storage`. Rails apps generated with
SQLite already use that directory. For other apps, set the database path from
`SHIP_SQLITE_PATH`. For supported relational providers, Rails receives a
`DATABASE_URL` assembled from the shared `DB_*` settings when the project has
not set its own URL. Keep your application's own connection and storage config
for other providers.
Bundle the adapter for your primary Rails database before starting the stack.
For PostgreSQL, run `bundle add pg` and use `ship rails db:prepare`.

Choose ClickHouse in the Database picker. To use it alongside another
database, add it through **Other named services** or the command line.

```sh
ship init --defaults --database postgres --add database:clickhouse:warehouse
ship up
ship db warehouse
```

The Ruby service receives `CLICKHOUSE_HTTP_URL`, `CLICKHOUSE_HOST`,
`CLICKHOUSE_PORT`, `CLICKHOUSE_DB`, `CLICKHOUSE_USER`, and
`CLICKHOUSE_PASSWORD`. The HTTP and native ports are 8123 and 9000, respectively.
ClickHouse stays on the Compose network unless you include
`clickhouse:8123` or `clickhouse:9000` in `portPublishing` for that environment.
Use `clickhouse-warehouse` as the service name for the example above. That
instance has separate storage and uses variables prefixed with `WAREHOUSE_`.
Set its `WAREHOUSE_CLICKHOUSE_PASSWORD` in `.env.production` before exporting
settings.

Ship detects the Solid Queue, GoodJob, and Sidekiq gems and can add their
worker processes to the stack. Rails owns the Solid Queue, Solid Cache, and
Solid Cable configuration and migrations. For a Solid Queue worker in
development, enable the adapter in Rails, configure its queue database, and
run `ship rails db:prepare` before starting the worker. A Redis or Valkey instance named
`sidekiq` supplies `SIDEKIQ_REDIS_URL`, which the app can use in its Sidekiq
client and server configuration. AnyCable uses Rails HTTP RPC at
`/_anycable`. Configure the Rails Action Cable adapter and client to use AnyCable
and set the production secret, public URL, and allowed origins.

Select `ship init --frontend node` to use the development Node service. Use
`ship npm`, `ship pnpm`, `ship yarn`, or `ship bun` for the installed manager.
For production assets, use `ship init --node-assets`. Ship detects Rails asset
pipelines, and the lockfile selects the package manager unless you configure it
explicitly.

## Files and customization

- `ship.json` describes the stack in the shared format. Use `additionalServices`
  for named instances, `processes` for additional commands from the app image,
  and `deployCommands` for one-off production commands.
- Ship regenerates the Compose files and `docker/ship/` templates. Add changes
  in `docker-compose.override.yml` for development or
  `docker-compose.production.override.yml` for production.
- `ship init` lists changes in `.env`, `.env.example`, `.env.production`, and
  `.env.production.example`. It preserves custom settings and credentials,
  refreshes generated service connections, and removes unused generated
  defaults. The example files use blank placeholders for private values.
  Use `build.publicEnv` for public build
  inputs and `.ship-secrets/NAME` with `build.secrets` for temporary BuildKit
  secrets. When enabled, `build.npmrc` uses `.ship-secrets/npmrc`.
- `ship check` validates configuration offline. Add `--compose` to validate
  the generated development stack. `ship doctor` checks Docker and shows the
  state of running services. Both accept `--json` for scripting.
- An explicit `extensions` entry can load a trusted local Ruby service
  definition. See [the extension format](docs/extensions.md).

## Production

```sh
ship build
ship release --tag 1.0.0
```

The release lands in `dist/ship/1.0.0`. It contains the Compose configuration,
built image archives and their checksums, digest-pinned registry references,
and a release manifest. Use `--no-env` to supply settings on the destination.
The release README includes image loading, deployment commands, and startup.

## Verify changes

Run `ruby test/contract.rb` and `ruby test/terminal.rb` from this checkout.
With Docker and the sibling spec's Node dependencies installed, run
`test/docker-smoke.sh ../com.ship.spec` for an end-to-end Rack and ClickHouse
test that checks the config and the exported release against the spec.

Run `test/framework-smoke.sh rails` to scaffold and boot a disposable Rails
project, or substitute `hanami`, `sinatra`, or `roda`. This test uses Bundler
and RubyGems on the host to prepare the throwaway application.
