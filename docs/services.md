# Services for Ruby applications

Run `ship init` to choose one primary provider per service group. Ruby Ship
starts the selected containers and supplies connection settings. Your app
adds its own client gems and configures those clients to use the settings.
[Service catalog](../README.md#services) · [Shared environment contract](https://github.com/ship-ecosystem/spec/blob/main/docs/service-environment.md)

## Adding and renaming services

Add a service to an existing project by running `ship init` again or specifying
its group and provider on the command line.

```sh
ship init --defaults --service cache=redis
ship init --defaults --add database:clickhouse:warehouse
ship up
ship db warehouse
```

The named ClickHouse service is `clickhouse-warehouse`. It gets an independent
volume and `WAREHOUSE_CLICKHOUSE_*` variables. If you change its Compose name,
use `serviceNames` with the original resource name. For example,
`"serviceNames": {"clickhouse-warehouse": "analytics-db"}` preserves its volume
identity and updates the app's connection settings. `ship db warehouse` still
uses the instance name.

ClickHouse exposes HTTP on 8123 and its native client protocol on 9000. Keep
both on the Compose network unless a host tool needs access. The primary
service supplies `CLICKHOUSE_HTTP_URL`, `CLICKHOUSE_HOST`, `CLICKHOUSE_PORT`,
`CLICKHOUSE_DB`, `CLICKHOUSE_USER`, and `CLICKHOUSE_PASSWORD`.
Set `WAREHOUSE_CLICKHOUSE_PASSWORD` in `.env.production` if you include the
named instance in production.

## Rails database setup

| Provider | Active Record adapter gem |
| --- | --- |
| SQLite | `sqlite3` |
| PostgreSQL | `pg` |
| MySQL or MariaDB | `mysql2` |
| SQL Server | `activerecord-sqlserver-adapter` |

Update your app's `Gemfile.lock` before starting a stack that uses the adapter.
For relational database services, Ruby Ship can assemble `DATABASE_URL` from
`DB_*` if the Rails app has not supplied its own URL. Keep adapter-specific
and multi-database settings in `config/database.yml`. For example, with
PostgreSQL installed in the bundle, run these commands.

```sh
ship init --defaults --database postgres
ship up
ship rails db:prepare
```

SQLite runs inside the Ruby process and uses a named volume at `/app/storage`.
Rails apps generated with SQLite already use that directory. For other apps,
read `SHIP_SQLITE_PATH` for the database file. `ship db` opens the selected
provider's database client. For MongoDB, `--mongodb-mode standalone` selects a
single server. The default single-member replica set enables transactions and
change streams on one server.

## Background workers

**Processes to run** suggests Solid Queue, GoodJob, or Sidekiq when detected in
`Gemfile.lock`. Solid Queue also needs `bin/jobs`. Enable a worker after
configuring its adapter and dependencies in the app.

- Solid Queue and GoodJob use the app's database configuration and migrations.
  Run `ship rails db:prepare` to initialize a development database. Configure
  any dedicated queue database and add the preparation command to `deployCommands`
  for releases.
- Sidekiq can use the primary Redis or Valkey connection. A Redis or Valkey
  service named `sidekiq` supplies a dedicated `SIDEKIQ_REDIS_URL`. Configure
  the Sidekiq client and server to use that variable when provided.

## Real-time messaging

AnyCable is available for Rails apps with `anycable-rails` or
`anycable-rails-core` in the bundle. Ruby Ship configures its HTTP RPC endpoint
at `/_anycable`. Configure your Action Cable adapter and browser client, then
provide the production secret, public URL, and allowed origins. Centrifugo and
Mercure can serve other Ruby apps through their own client integrations.

## Other services

- Use Mailpit to catch development SMTP traffic. Ruby Ship supplies `MAIL_HOST`
  and `MAIL_PORT`; configure your mailer to read them. Use your own production
  SMTP settings in `.env.production`.
- For Garage, SeaweedFS, RustFS, or Silo, configure your S3 client (or Rails
  Active Storage) to use the `AWS_*` settings and create the bucket before
  uploading data. Check the provider's image requirements for your target
  platform.
- Selenium and Playwright provide browser endpoints for the app's test client.
  The app has the development network alias `ship-app.test`. Cypress can be
  run with `ship test`. Mailpit, browser testing, and the development Node
  service stay in the development stack.
- For a managed database, cache, or broker, leave that category unset and
  supply the application's connection setting through its runtime environment.
