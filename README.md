# Ruby Ship

[![Ruby Ship CI](https://github.com/ship-ecosystem/ruby-ship/actions/workflows/ci.yml/badge.svg?branch=main&event=push)](https://github.com/ship-ecosystem/ruby-ship/actions/workflows/ci.yml)
[![RubyGems version](https://img.shields.io/gem/v/ruby-ship)](https://rubygems.org/gems/ruby-ship)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE.md)

Docker development environments and portable production releases for Rails,
Hanami, Sinatra, Roda, and Rack applications. Ruby Ship supplies the Ruby
runtimes and tooling for the shared `ship.json` configuration, CLI workflow, and
`ship-release` format. [Ship specification](https://github.com/ship-ecosystem/spec)

## Contents

- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Commands](#commands)
- [Services](#services)
  - [Frameworks and runtimes](#frameworks-and-runtimes)
- [Configuration (`ship.json`)](#configuration-shipjson)
- [Production releases](#production-releases)
- [HTTPS / TLS](#https--tls)
- [Backing up data volumes](#backing-up-data-volumes)
- [Development files and volumes](#development-files-and-volumes)
- [Customizing the stack](#customizing-the-stack)
- [Extending Ship](#extending-ship)
- [Architecture](#architecture)
- [Contributing](#contributing)
- [License](#license)

## Requirements

- Ruby 3.3 or later and Bundler on the host.
- Docker Engine or Docker Desktop with Linux containers and Docker Compose.
- An app with a `Gemfile`, a `Gemfile.lock` with an exact `BUNDLED WITH` version,
  and a `config.ru`. Include the Linux platforms you build and deploy on in the
  lockfile.
- Puma in the app bundle for the default server. Falcon and Thruster have their
  own gem requirements. [Framework and server setup](docs/standalone-runtimes.md)

## Quick start

Add Ruby Ship to your app's `Gemfile` as a development dependency.

```ruby
gem "ruby-ship", "~> 0.1.0", group: :development, require: false
```

Install the bundle from the app directory and start the development stack.

```sh
bundle config set --local path vendor/bundle
bundle install
bundle exec ship init
bundle exec ship up
bundle exec ship logs --follow
```

Commit `Gemfile` and `Gemfile.lock` so collaborators can use `bundle install`.
Keep `.bundle/` and `vendor/bundle/` local. The rest of this guide uses `ship`
as shorthand for `bundle exec ship`. To try an unpublished checkout from the
app directory, run `ruby /path/to/ruby-ship/exe/ship init`.

`ship init` detects the framework and walks through the runtime, service
categories, providers, named instances, frontend tooling, processes, deploy
commands, Compose service names, external networks, and port publishing. Move
with the arrow keys and Enter, use Space to toggle multiple selections, press
Ctrl+U to go back, or Ctrl+C to cancel. Leave optional text fields blank to clear
those values. Select **None** to disable an optional provider.

`ship up` shows published HTTP endpoints once containers are ready. Use the
reported address to open the app. For automation, supply choices explicitly.

```sh
ship init --no-interaction --name warehouse-app --database postgres --cache redis
ship check
ship up
```

For Rails, install the matching adapter first and prepare the database with
`ship rails db:prepare`. You can register the same operation as a one-off deploy
command. [Rails database setup](docs/services.md#rails-database-setup) · [Deploy commands](docs/deployment.md#deploy-commands)

### Updating an existing project

Run `bundle update ruby-ship` and then `ship init` in the app directory. The
wizard starts from saved choices, regenerates the managed Docker files, and
lists additions, updates, and removals across all four environment files.
Commit `ship.json`, the generated Compose and `docker/ship/` files, and the two
`.env` examples. Put local changes in Compose override files and keep your
private environment files out of Git. Replace any old `publishPorts` setting
with [explicit port lists](#configuration-shipjson), then run `ship check --compose`.
[Generated files and environment updates](docs/configuration.md)

## Commands

| Command | What it does |
| --- | --- |
| `ship init [--defaults]` | Configure the app and generate development and production files |
| `ship up [--no-build] [--wait-timeout SECONDS]` | Build and start development services, then wait for health checks |
| `ship down [--volumes]` | Stop development services. `--volumes` also removes named volumes such as database storage |
| `ship ps [OPTIONS]` | List development containers and published ports |
| `ship run [-e KEY=VALUE] [--] COMMAND [ARGS…]` | Run a command in a disposable app container, including before startup |
| `ship exec SERVICE COMMAND [ARGS…]` | Run a command in a running service |
| `ship shell [SERVICE]` | Open a shell, defaulting to the app service |
| `ship logs [-f] [--tail N] [SERVICE…]` | Read or follow service logs |
| `ship db [INSTANCE]` | Open a database client for the primary or named database |
| `ship bundle [ARGS…]` | Run Bundler inside the app container |
| `ship ruby [ARGS…]`, `ship rake [ARGS…]` | Run Ruby or Rake under the app bundle |
| `ship rails [ARGS…]`, `ship hanami [ARGS…]` | Run the selected framework's CLI |
| `ship npm`, `ship pnpm`, `ship yarn`, `ship bun` | Run frontend package commands in the container |
| `ship package-manager TOOL [VERSION]` | Set the frontend tool and optional exact version, then regenerate templates |
| `ship test [ARGS…]` | Run Cypress when selected, Rails tests for Rails, or `rake test` for other apps |
| `ship check [--compose] [--json]` | Validate project settings offline or also check the generated development Compose model |
| `ship doctor [--json]` | Check Docker, Compose configuration, and service state |
| `ship build [--tag TAG] [--platform OS/ARCH] [--no-cache]` | Build the production images |
| `ship release --tag TAG [--no-env] [--force]` | Build and export a portable release |
| `ship help [COMMAND]`, `ship --version` | Show usage or the installed version |

Pass `-C DIRECTORY` before the command to target another project. For a running
app, framework and Ruby commands use the existing app container. They can also
run in a disposable container while the stack is stopped.

### Image build output

Ship shows a progress indicator while Docker builds, hides successful build
logs, and prints diagnostics on failure. Use `ship --verbose up`,
`ship --verbose run -- bundle check`, or `ship --verbose build` to stream the
full build output. Container startup and service logs have their own output.

## Services

| Group | Built-in providers |
| --- | --- |
| `database` | PostgreSQL, MySQL, MariaDB, MongoDB, SQL Server, SQLite, ClickHouse |
| `cache` | Redis, Valkey, Memcached |
| `broker` | RabbitMQ |
| `mail` | Mailpit |
| `search` | Meilisearch, Elasticsearch, Typesense |
| `storage` | Garage, SeaweedFS, RustFS, Silo |
| `broadcasting` | Centrifugo, Mercure, AnyCable for Rails |
| `testing` | Selenium, Playwright, Cypress |
| `frontend` | Node.js with npm, pnpm, Yarn, or Bun |

Choose one primary provider per group. Use **Other named services** to add
another provider or instance with its own connection settings and data volume.
For example, to keep PostgreSQL as the primary database and add ClickHouse,
run `ship init --defaults --database postgres --add database:clickhouse:warehouse`.
Once the stack is up, `ship db warehouse` opens its client.

Enable Solid Queue, Sidekiq, and GoodJob from **Processes to run** when the app
bundle contains the matching dependencies. Custom workers, schedulers, and
HTTP services share the app image. [Service setup and connection settings](docs/services.md)

### Frameworks and runtimes

| Framework | Default development entry point | Production |
| --- | --- | --- |
| Rails (`rails`) | `bin/rails server` with Puma | Puma or Puma with Thruster |
| Hanami (`hanami`) | `hanami server` | Puma with `config.ru` |
| Sinatra (`sinatra`), Roda (`roda`), Generic Rack (`rack`) | Puma with `config.ru` | Puma with `config.ru` |

Use `ship init --server falcon` for a Rack application with Falcon in its
bundle. Ship uses the app's Ruby and Bundler declarations to build its image.
[Runtime selection, version pinning, and health checks](docs/standalone-runtimes.md)

## Configuration (`ship.json`)

```json
{
  "$schema": "https://raw.githubusercontent.com/ship-ecosystem/spec/main/schemas/ship.schema.json",
  "name": "warehouse-app",
  "framework": "rack",
  "server": "puma",
  "port": 3000,
  "services": { "database": "postgres", "cache": "redis" },
  "additionalServices": [
    { "group": "database", "service": "clickhouse", "name": "warehouse" }
  ],
  "portPublishing": {
    "development": ["app:3000"],
    "production": []
  }
}
```

Use **Publish development ports** and **Publish production ports** in the
wizard to choose which endpoints are reachable from the host. Development
bindings use localhost. A production reverse proxy on Docker can reach HTTP
services through `externalNetwork`. [Configuration, processes, and environment files](docs/configuration.md)

Use `build.publicEnv` for public asset configuration, `build.secrets` for
BuildKit credentials, and `build.npmrc` for private npm registry configuration.
[Build and frontend settings](docs/build-environment.md)

If you previously used `publishPorts` or `--publish-ports`, use
`portPublishing` or `--publish-production app:3000` instead. Without a
`portPublishing` setting, development uses the default mappings and production
publishes no ports.

## Production releases

```sh
ship check
ship build
ship release --tag 1.2.0 --no-env
```

### `.env.production`

Set the release's runtime credentials and public URLs here. By default, the
release includes this file as its own `.env`. With `--no-env`, provide the
settings on the deployment host.

### Release artifact contents

The release goes to `dist/ship/1.2.0` with a standalone Compose file, image
archives, their checksums, digest-pinned registry image references, and a
`release.json` manifest. If you configure deploy commands, Ship includes
`deploy-commands.sh`. [Build, transfer, and deploy an app release](docs/deployment.md)

### CI/CD

Build the artifact on a runner with Docker and Compose, validate the folder
against the shared release contract, and follow its generated deployment
instructions on the destination.

<a id="https-and-reverse-proxies"></a>

## HTTPS / TLS

Use an HTTPS reverse proxy for public deployments. Create a Docker network for
it and set `externalNetwork` in `ship.json`. Ship attaches HTTP endpoints to
that network. Set `APP_URL` to the public HTTPS URL in `.env.production` and
configure the app's allowed hosts, forwarded headers, and WebSocket settings
as needed. [Reverse proxy and deployment setup](docs/deployment.md#https-and-external-networks)

## Backing up data volumes

Keep backups of database and other persistent volumes before running
`ship down --volumes` or changing providers. Use the database's own backup
and restore tools for live data. A portable release carries images and
configuration. Back up and move data separately. [Volumes and data](docs/deployment.md#volumes-and-data)

## Development files and volumes

The development app mounts the project at `/app`. On Linux, Ship builds the
default development user with the host UID/GID so app commands can write to
the checkout. Use `ship init --defaults --no-host-user` for UID/GID 1000.
For Vite, enable the Node service and configure the dev server to listen on
`0.0.0.0`. [Frontend development](docs/build-environment.md#frontend-development)

Use a distinct project name and host ports for each checkout you run at the
same time. In the publishing wizard, select port `0` to let Docker choose an
available host port. Find the assigned port in `ship up` or `ship ps`.

## Customizing the stack

Put development overrides in `docker-compose.override.yml` and portable
production overrides in `docker-compose.production.override.yml`. Keep
generated Compose files reproducible from `ship.json` and these overrides.

## Extending Ship

Register reusable service definitions in a trusted Ruby file listed in
`extensions`. [Service extensions](docs/extensions.md)

## Architecture

`exe/ship` loads the command line from `lib/ship/cli.rb`. `setup.rb` collects
selections, `application.rb` adapts Ruby apps, and `services.rb` loads the
built-in catalog in `templates/services.json`. `project.rb`, `compose.rb`, and
`environment_files.rb` generate the stack and settings. `release.rb` exports
production bundles. The `schema/` files mirror the shared Ship contracts.

## Contributing

From this checkout, run the contract and terminal checks.

```sh
ruby test/contract.rb
ruby test/terminal.rb
```

With Docker and the spec checkout's Node dependencies installed, run
`test/docker-smoke.sh ../com.ship.spec` to exercise a Rack app, ClickHouse, and a
portable production release. Run `test/framework-smoke.sh rails` in an isolated
Ruby gem environment to test a disposable Rails app. The same script accepts
`hanami`, `sinatra`, or `roda`. [Maintainer release guide](docs/releasing.md)

## License

Ruby Ship is available under the MIT license. [License text](LICENSE.md)
