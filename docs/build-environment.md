# Build and frontend settings

Ship uses `.env` and `.env.production` for runtime settings. Declare build-time
values separately in `ship.json`.

```json
{
  "build": {
    "publicEnv": { "VITE_API_URL": "https://api.example.com" },
    "secrets": ["BUNDLE_GEMS__EXAMPLE__COM"],
    "npmrc": true
  }
}
```

`publicEnv` values are available in development and as production asset build
arguments. Anything compiled into browser assets is public. Store private
values in `.ship-secrets/NAME` for the corresponding `secrets` entry.
In the example, `.ship-secrets/BUNDLE_GEMS__EXAMPLE__COM` supplies Bundler's
credentials for `gems.example.com` through a temporary BuildKit mount.

With `npmrc` enabled, place the registry configuration in
`.ship-secrets/npmrc`. Ship mounts the file for the production Node asset
installation and for development commands in the Node service when selected.
Keep that directory out of Git. Ship excludes it from the build context and
mounts credentials for the operations that need them.

Use `ship --verbose build` to inspect build output. A missing BuildKit secret
file fails the build. [Image build output](../README.md#image-build-output)

## Frontend development

Enable the Node service when the app uses a separate asset development server.
For Vite, configure it to listen on `0.0.0.0` and use the published host port
for browser connections and HMR. The Node service shares the source checkout
and stores `node_modules` in a named volume.

```sh
ship init --defaults --frontend node --publish-development app:3000,node:5173
ship up
ship npm ci
ship npm run dev -- --host 0.0.0.0
```

Use the matching `ship npm`, `ship pnpm`, `ship yarn`, or `ship bun` command.
`ship package-manager pnpm VERSION` writes the selection to `ship.json`
and regenerates the templates. Update the app's lockfile when switching
package managers.

## Production assets

Use `ship init --defaults --node-assets` to build Node assets in the production
image. Ship detects `jsbundling-rails`, `cssbundling-rails`, and `vite_rails`
when the app has a `package.json`. Keep the corresponding lockfile in the app.
The manager comes from `ship.json`, the `packageManager` declaration in
`package.json`, or the project's lockfile. Set an exact `packageManagerVersion`
when you need to pin the tool independently.

Ruby Ship runs Rails asset precompilation for Propshaft or Sprockets. For an
app with Node assets and its own `build` script, Ship runs that script when the
Rails asset pipeline and Vite Ruby are absent. Apps serve their compiled
assets through their configured app server or reverse proxy.
