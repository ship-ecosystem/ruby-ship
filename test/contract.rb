require "tmpdir"
require "fileutils"
require "open3"
require_relative "../lib/ship"

def assert(message, &check)
  raise message unless check.call
end

Dir.mktmpdir("ruby-ship-") do |root|
  FileUtils.cp_r(Dir.glob(File.join(__dir__, "fixtures/rack/*")), root)
  data = {
    "$schema" => Ship::Config::SCHEMA, "name" => "contract-example", "framework" => "rack",
    "services" => { "database" => "postgres", "analytics" => "clickhouse", "mail" => "mailpit" },
    "additionalServices" => [{ "group" => "analytics", "service" => "clickhouse", "name" => "warehouse" }],
    "serviceNames" => { "clickhouse-warehouse" => "warehouse-db" },
    "portPublishing" => { "development" => ["app:3000", "clickhouse:8123"], "production" => [] },
    "processes" => { "worker" => ["bundle", "exec", "ruby", "worker.rb"] },
    "externalNetwork" => "proxy"
  }
  project = Ship::Project.new(Ship::Config.new(root, data))
  assert("Rack fixture validation failed") { project.check.empty? }
  assert("No files generated") { project.regenerate(write_config: true).length > 7 }
  assert("Regeneration should be idempotent") { project.regenerate(write_config: true).empty? }
  development = project.development.model.fetch("services")
  production = project.production.model.fetch("services")
  context = production.fetch("app").fetch("environment")
  assert("ClickHouse must coexist with the primary database") { context["DB_HOST"] == "postgres" && context["CLICKHOUSE_HOST"] == "clickhouse" }
  assert("Named ClickHouse must use the renamed hostname") { context["WAREHOUSE_CLICKHOUSE_HTTP_URL"] == "http://warehouse-db:8123" }
  assert("The renamed service must keep its storage name") { production.fetch("warehouse-db").fetch("volumes") == ["clickhouse-warehouse_data:/var/lib/clickhouse"] }
  assert("ClickHouse should only publish opted-in ports") { development.fetch("clickhouse").fetch("ports").first["host_ip"] == "127.0.0.1" && !production.fetch("clickhouse").key?("ports") }
  assert("Private database credentials must be required") { project.production.settings.fetch("CLICKHOUSE_PASSWORD")["required"] }
  assert("Mailpit is development-only") { development.key?("mailpit") && !production.key?("mailpit") }
  assert("External network should only reach HTTP endpoints") { production.fetch("app").fetch("networks").key?("ship_external_1") && !production.fetch("clickhouse").key?("networks") }
  assert("Worker reuses app image") { production.fetch("worker")["image"] == production.fetch("app")["image"] }
  File.open(project.path(".env"), "a") { |file| file.puts("USER_SETTING=preserve-me") }
  project.regenerate
  assert("Regeneration must preserve local settings") { File.read(project.path(".env")).include?("USER_SETTING=preserve-me") }

  File.write(project.path("package.json"), JSON.generate("packageManager" => "pnpm@10.12.1"))
  File.write(project.path("pnpm-lock.yaml"), "lockfileVersion: '9.0'\n")
  build = { "secrets" => ["BUNDLE_GEMS__EXAMPLE__COM"], "npmrc" => true }
  assets = Ship::Project.new(Ship::Config.new(root, data.merge("nodeAssets" => true, "build" => build)))
  assets.regenerate
  image = File.read(project.path("docker/ship/Dockerfile"))
  assert("Node tooling must honor the package manager version") { image.include?("pnpm@10.12.1") }
  assert("Bundler must receive its temporary build secret") { image.match?(/env=BUNDLE_GEMS__EXAMPLE__COM,required=true bundle install/) }
  assert("Build credentials must never be mounted at app runtime") do
    [assets.development, assets.production].all? do |compose|
      model = compose.model.fetch("services").fetch("app")
      !model.key?("secrets") && !model.fetch("environment").key?("BUNDLE_GEMS__EXAMPLE__COM")
    end
  end
end

Dir.mktmpdir("ruby-ship-rails-adapter-") do |root|
  FileUtils.cp_r(Dir.glob(File.join(__dir__, "fixtures/rack/*")), root)
  FileUtils.mkdir_p([File.join(root, "bin"), File.join(root, "config")])
  FileUtils.touch([File.join(root, "bin/rails"), File.join(root, "config/application.rb"), File.join(root, "config/database.yml")])
  lockfile = File.join(root, "Gemfile.lock")
  locked = File.read(lockfile).sub("  specs:\n", "  specs:\n    activerecord (8.1.0)\n")
  File.write(lockfile, locked)
  config = Ship::Config.new(root, "services" => { "database" => "postgres" })
  project = Ship::Project.new(config)
  assert("Rails must diagnose a missing PostgreSQL adapter before building") { project.check.any? { |message| message.include?("bundle add pg") } }
  File.write(lockfile, locked.sub("  specs:\n", "  specs:\n    pg (1.7.0-x86_64-linux)\n"))
  project = Ship::Project.new(config)
  assert("Rails should accept a platform-specific pg gem in the lockfile") { project.check.empty? }
  command = %w[bundle exec rails db:prepare]
  assert("Rails commands in a running container need the same environment as startup") do
    project.app.exec_command(command) == [*Ship::Application::ENTRYPOINT, *command]
  end
end

Dir.mktmpdir("ruby-ship-environment-reconcile-") do |root|
  FileUtils.cp_r(Dir.glob(File.join(__dir__, "fixtures/rack/*")), root)
  config = {
    "services" => { "database" => "postgres", "testing" => "selenium" },
    "additionalServices" => [{ "group" => "database", "service" => "clickhouse", "name" => "warehouse" }]
  }
  project = Ship::Project.new(Ship::Config.new(root, config))
  File.write(project.path(".env.example"), "# Application template\r\nEXPORTABLE_SETTING=sample\r\n")
  first = {}
  project.regenerate(environment_report: first)
  assert("Every environment file needs its own report") { first.keys == Ship::EnvironmentFiles::FILES.keys }
  assert("A fresh development env should be seeded from its example") do
    File.read(project.path(".env")).include?("EXPORTABLE_SETTING=sample\r\n")
  end
  assert("Private files must be created with private permissions") { File.stat(project.path(".env")).mode & 0o777 == 0o600 }

  local = project.path(".env")
  content = File.read(local).sub(/^WAREHOUSE_CLICKHOUSE_HOST=.*\r$/, "export WAREHOUSE_CLICKHOUSE_HOST=\"clickhouse-warehouse\" # keep this comment\r")
  File.write(local, content + "CUSTOM_TOKEN=my-private-dev-value\r\nMULTILINE='keep\r\nIN_STRING=literal\r\nlast'\r\n")
  production = project.path(".env.production")
  File.open(production, "a") do |file|
    file.puts("CYPRESS_BASE_URL=http://legacy-test # old comment")
    file.puts("CUSTOM_SECRET=my-private-production-value")
  end
  config["serviceNames"] = { "clickhouse-warehouse" => "renamed-warehouse" }
  config["services"].delete("testing")
  project = Ship::Project.new(Ship::Config.new(root, config))
  report = {}
  project.regenerate(environment_report: report)
  data = File.read(local)
  assert("Managed hostnames must track renames while preserving comments and line endings") do
    data.include?("export WAREHOUSE_CLICKHOUSE_HOST=\"renamed-warehouse\" # keep this comment\r\n")
  end
  assert("Reconciliation must preserve custom assignments and multiline values") do
    data.include?("CUSTOM_TOKEN=my-private-dev-value\r\n") &&
      data.include?("MULTILINE='keep\r\nIN_STRING=literal\r\nlast'\r\n")
  end
  assert("Removed development-only values must leave production without losing inline comments") do
    content = File.read(production)
    !content.include?("CYPRESS_BASE_URL") && content.include?("# old comment")
  end
  assert("Environment tables must report each kind of per-key change") do
    {
      ".env" => { "WAREHOUSE_CLICKHOUSE_HOST" => "Updated", "CUSTOM_TOKEN" => "Unchanged", "SELENIUM_REMOTE_URL" => "Removed" },
      ".env.example" => { "CUSTOM_TOKEN" => "Added" }, ".env.production" => { "CYPRESS_BASE_URL" => "Removed" }
    }.all? do |file, expected|
      actual = report.fetch(file).to_h { |key, _, _, status| [key, status] }
      expected.all? { |key, status| actual[key] == status }
    end
  end
  assert("Custom keys and credentials must stay private") do
    templates = %w[.env.example .env.production.example].map { |file| File.read(project.path(file)) }.join
    text = templates + report.inspect
    templates.include?("CUSTOM_TOKEN=") && templates.include?("CUSTOM_SECRET=") &&
      !text.include?("my-private-") && !templates.include?("IN_STRING=")
  end
  assert("A repeat of environment reconciliation must leave the files current") { project.regenerate.empty? }
  project.regenerate(host_ports: { "development" => { "APP_PORT" => "62000" } })
  assert("The generated local URL must follow the chosen development host port") do
    File.read(local).include?('APP_URL="http://localhost:62000"')
  end
  File.write(local, File.read(local).sub('APP_URL="http://localhost:62000"', 'APP_URL="https://custom.test"'))
  project.regenerate(host_ports: { "development" => { "APP_PORT" => "62001" } })
  assert("A custom public URL must survive a host port change") do
    File.read(local).include?('APP_URL="https://custom.test"')
  end
end

contracts = JSON.parse(File.read(File.join(Ship::Config::ROOT, "schema/service-environment.json")))
contracts.each do |key, keys|
  group = Ship::Services::CATALOG.fetch(key).fetch("group")
  config = Ship::Config.new(Dir.pwd, "services" => { group => key })
  instance = Ship::Services.new(config).instances.fetch(0)
  assert("Missing shared service environment keys for #{key}") do
    (keys - instance.model(false, config).fetch("environment").keys).empty?
  end
end

entrypoint = File.join(Ship::Config::ROOT, "templates", "entrypoint.rb")
settings = { "RAILS_ENV" => "production", "SHIP_DATABASE" => "sqlite", "DATABASE_URL" => nil,
             "DB_HOST" => nil, "SHIP_SQLITE_PATH" => "/app/storage/production.sqlite3" }
output, status = Open3.capture2(settings, RbConfig.ruby, entrypoint, RbConfig.ruby, "-e", 'print ENV["DATABASE_URL"]')
assert("Rails production SQLite must use persistent storage") { status.success? && output == "sqlite3:/app/storage/production.sqlite3" }
output, status = Open3.capture2(settings.merge("RAILS_ENV" => "test"), RbConfig.ruby, entrypoint, RbConfig.ruby, "-e", 'print ENV["DATABASE_URL"]')
assert("Rails tests must keep their own SQLite configuration") { status.success? && output.empty? }

puts "Ruby Ship configuration, Compose generation, and service contracts passed."
