# Production application releases

`ship build` builds the project-owned production images. `ship release` builds
and packages them for a destination with Docker and Compose. Use `--platform`
when the deployment host requires a different Linux architecture, and make
sure the project's gems and service images support it.

```sh
ship check
ship release --tag 1.2.0 --platform linux/amd64 --no-env
```

Use a tag that identifies the app release. To rebuild an existing release
directory, use `--force`. Keep runtime credentials in `.env.production`.
By default, the release carries them in `.env`. Pass `--no-env` to transfer
configuration and images separately from production credentials.

| Release path | Contents |
| --- | --- |
| `docker-compose.yml` | Standalone production stack with digest-pinned registry images |
| `images/*.tar` | One archive per project-owned image |
| `release.json` | Platform, image checksums and references, environment keys, HTTP endpoints, services, and required networks |
| `deploy-commands.sh` | Optional one-off commands to run before startup |
| `.env` | Production settings, included unless `--no-env` is used |
| `README.md` | Commands for the exact images and services in the release |

## Transfer and start the release

Transfer the complete `dist/ship/1.2.0/` directory. On the destination, check the
image archive hashes against `release.json`, provision `.env` if needed, and
create any external networks listed in the manifest. From that directory, run
the commands in its generated `README.md`. Load local archives with
`docker load -i`, pull registry services, run the deploy script if present, and
start services with `docker compose up -d --wait`.

In CI, use a runner with Docker to build the release and store the generated
directory as the deployment artifact. Use `--no-env` and provide runtime
settings on the destination when the artifact is shared.

The destination uses the transferred images and Compose file. Application
source is already in the app image. Production overrides must remain portable.
Use named volumes for runtime data, bake app files into the image, and supply
runtime settings in `.env`. [Ship release contract](https://github.com/ship-ecosystem/spec/blob/main/docs/release-contract.md)

## Deploy commands

Store commands such as migrations in `deployCommands` or add them through
**Deploy commands** in the wizard. For Rails, for example, use the command below.

```sh
ship init --defaults --deploy-command 'bundle exec rails db:prepare'
```

`deploy-commands.sh` starts and waits for infrastructure before running each
command in a disposable container using the production app image. It stops on
failure. Keep migrations safe to rerun if a deployment is retried.

## HTTPS and external networks

Create a Docker network shared with your HTTPS reverse proxy. Configure the
proxy to join it, then use the same name in Ship.

```sh
docker network create ship-proxy
ship init --defaults --external-network ship-proxy --publish-production none
```

Ship connects the app and declared HTTP endpoints to the external network.
Route to the app's effective Compose service name and container port. Give
services distinct names when multiple projects share a proxy network. Set the
production `APP_URL` and any public endpoint URLs such as `MERCURE_PUBLIC_URL`
for the app's public HTTPS addresses. The generated release README lists the
network setup before startup.

## Volumes and data

Named volumes are scoped to the Compose project. Find their names with
`docker volume ls --filter label=com.docker.compose.project=warehouse-app`,
substituting your `ship.json` project name. Use provider tools for consistent
backups and restore the data on the destination before shifting traffic. Stop
SQLite writers before copying the SQLite database or take a consistent SQLite
backup. Container recreation normally reuses volumes; `ship down --volumes`
removes them. The release format carries image archives and stack configuration,
so data transfer is a separate deployment step.
