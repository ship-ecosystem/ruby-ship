# Frameworks and Ruby servers

Run Ship at the root of a Rack-compatible application. It reads `.ruby-version`,
`Gemfile.lock`, and framework files to select defaults. Use `ship init --framework KEY`
to choose a framework explicitly.

| Key | Detection | Development with the default server |
| --- | --- | --- |
| `rails` | `bin/rails` and `config/application.rb` | `bin/rails server` on `0.0.0.0` |
| `hanami` | `config/app.rb` and the `hanami` gem | `hanami server` on `0.0.0.0` |
| `sinatra` | `sinatra` in `Gemfile.lock` | Puma running `config.ru` |
| `roda` | `roda` in `Gemfile.lock` | Puma running `config.ru` |
| `rack` | Generic Rack fallback | Puma running `config.ru` |

Hanami development reloads code when the project has a `Guardfile` and
`hanami-reloader` in its bundle. For Sinatra, Roda, and other Rack apps,
configure reloading in the app or restart the app container after code changes.

## Ruby and Bundler versions

Ruby Ship supports MRI branches 3.3, 3.4, and 4.0 in its Docker images. It uses
an exact version from `.ruby-version` or the `RUBY VERSION` in `Gemfile.lock`.
For a branch-only declaration it uses the patch version listed in the Ruby Ship
source. The default is the Ruby 3.4 branch. Update the app's pin and rebuild to
apply Ruby fixes. [Ruby patch versions](../lib/ship/application.rb)

Bundler comes from the `BUNDLED WITH` entry in `Gemfile.lock`. If you build or
deploy onto Linux, add the applicable lockfile platforms before generating or
building the stack.

```sh
bundle lock --add-platform x86_64-linux aarch64-linux
```

## Server profiles

| Profile | App gems | Behavior |
| --- | --- | --- |
| `puma` | `puma` | Framework development command where available. Puma runs `config.ru` in production |
| `thruster` | `puma`, `thruster` | Rails development command. In production, Thruster publishes the app port and forwards to Puma on a private loopback port |
| `falcon` | `falcon` | Falcon serves the Rack app directly in both environments |

```sh
ship init --defaults --server falcon
ship up
```

The default app port inside Docker is 3000. Change it with `ship init --port`
when the app requires a different container port. Ship probes the detected
Rails health route when available and uses a TCP check for other app servers.
Use the port publishing settings to change the host binding. [Port publishing](configuration.md#port-publishing)

Use `ship bundle`, `ship ruby`, or `ship rake` for container-side commands.
`ship rails` and `ship hanami` are available for their respective adapters.
