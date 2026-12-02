# Service extensions

Add a project-relative Ruby file to `extensions` in `ship.json`. Ruby Ship
evaluates the selected file as trusted Ruby code on the host. The file returns
a hash with a `services` entry keyed by provider name. Existing provider names
are reserved for the built-in catalog.

```ruby
{
  "services" => {
    "proxy-cache" => {
      "group" => "proxy",
      "label" => "Proxy cache",
      "named" => true,
      "development" => {
        "compose" => {
          "image" => "nginx:alpine",
          "expose" => [80],
          "volumes" => ["proxy-cache-shipseed_data:/var/cache/nginx"]
        },
        "environment" => { "SHIPSEED_PROXY_CACHE_URL" => "http://shiphostname" }
      }
    }
  }
}
```

Select it with `ship init --defaults --service proxy=proxy-cache`.
Provide a `production` entry with the same structure to include the provider
in production. A mode can also declare an argv `shell` and an `http` array
whose items contain `port`, `role`, `health`, and `urlSetting`. HTTP endpoints
are listed in releases and connected to configured external networks.

In service values, Ruby Ship substitutes `shiphostname` with the effective
Compose name, including renames. A resource name ending in `-shipseed`
receives the instance suffix and keeps that suffix across Compose renames.
Use `SHIPSEED_` at the start of an environment variable to prefix keys for
named instances. For the primary instance the prefix is empty.
