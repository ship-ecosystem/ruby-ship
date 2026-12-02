# Configuration and generated files

`ship.json` records the project name, framework and server, selected services,
app-owned processes, port publishing, and deployment commands. Run `ship init`
again to update an existing project or use `ship init --defaults` to apply
scripted choices. Run `ship check` after editing the configuration directly.
The shared schema provides editor help for the keys. [Ship configuration schema](https://github.com/ship-ecosystem/spec/blob/main/schemas/ship.schema.json)

## Generated files

| Path | Purpose |
| --- | --- |
| `ship.json` | Project configuration shared by the team |
| `docker/ship/` | Dockerfiles, entrypoint, and service-specific files generated from the configuration |
| `docker-compose.generated.yml` | Development stack |
| `docker-compose.production.generated.yml` | Production stack used to build and release |
| `docker-compose.override.yml` | Optional development changes maintained by the app |
| `docker-compose.production.override.yml` | Optional production changes maintained by the app |

Ship regenerates its Dockerfiles and Compose models. Put Compose changes in the
override files and review the generated diff after updating Ruby Ship. Keep the
project name stable when you want to reuse existing named volumes.

## Environment files

| Path | Purpose |
| --- | --- |
| `.env` | Local development defaults and app settings |
| `.env.example` | Shareable development defaults and placeholders |
| `.env.production` | Private runtime configuration for production |
| `.env.production.example` | Shareable template for production settings |

`ship init` shows changes for all four files. It updates generated connection
endpoints as services or names change, removes obsolete generated defaults, and
preserves custom values and comments. The example files use blank placeholders
for credentials. Review the examples before committing them and keep `.env`,
`.env.production`, and `.ship-secrets/` private.

A generated service hostname is for container-to-container traffic. For a host
client, use a published port. For a public browser URL, supply the provider's
public URL setting. [Service environment contract](https://github.com/ship-ecosystem/spec/blob/main/docs/service-environment.md)

## Port publishing

Choose endpoints separately for development and production. The selector uses
`SERVICE:CONTAINER_PORT`, for example `app:3000` or `clickhouse-warehouse:8123`.
Use the resource name in `portPublishing`, even if `serviceNames` sets a
different hostname. Host port values live in `.env` and `.env.production`.
Set `APP_PORT=0` or enter `0` in the wizard for an automatically assigned host
port. `ship ps` displays the resulting mapping.

```sh
ship init --defaults --publish-development app:3000 --publish-production none
```

Development ports bind to `127.0.0.1`. Production published ports can be public.
Leave production publishing empty for services that receive traffic through a
Docker reverse proxy. [HTTPS and external networks](deployment.md#https-and-external-networks)

## Processes to run

Use **Processes to run** for commands that should run alongside the app. The
processes use the app image and receive its environment. Commands can be argv
arrays or shell strings. A process with an HTTP endpoint must listen on
`0.0.0.0` at its declared port. Set `urlSetting` to the environment key for its
public URL, and `health` for its optional readiness path.

```json
{
  "processes": {
    "worker": ["bundle", "exec", "sidekiq"],
    "events": {
      "command": ["bundle", "exec", "ruby", "bin/events"],
      "http": { "port": 8080, "role": "websocket", "health": "/up", "urlSetting": "EVENTS_URL" }
    }
  }
}
```

Use `ship logs --follow worker` to inspect a running process. Use
`ship init --defaults --remove-process worker` to remove it from the stack.
Store database migration or initialization commands in `deployCommands` so
they run as part of a deployment. [Deploy commands](deployment.md#deploy-commands)

## Service names

Select a primary provider under `services` and add more under
`additionalServices`. Set `serviceNames` to change Compose names shown in
`ship ps`, `ship logs`, and connection settings. Ship keeps named volume
identities when you rename a service. [Adding and renaming services](services.md#adding-and-renaming-services)
