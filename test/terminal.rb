require "pty"
require "timeout"
require "tmpdir"
require "fileutils"
require "json"
require "io/console"
require "yaml"
require "open3"

executive = File.expand_path("../exe/ship", __dir__)

Dir.mktmpdir("ruby-ship-terminal-") do |root|
  FileUtils.cp_r(Dir.glob(File.join(__dir__, "fixtures/rack/*")), root)
  FileUtils.mkdir_p([File.join(root, "bin"), File.join(root, "config")])
  FileUtils.touch([File.join(root, "bin/rails"), File.join(root, "config/application.rb")])
  File.write(File.join(root, "package.json"), '{"packageManager":"pnpm@10.12.1"}')
  File.write(File.join(root, "pnpm-lock.yaml"), "lockfileVersion: '9.0'\n")
  PTY.spawn({ "TERM" => "xterm-256color", "NO_COLOR" => nil }, RbConfig.ruby, executive, "-C", root, "init",
    "--add", "database:mongodb:documents", "--add", "storage:silo:files") do |reader, writer, pid|
    reader.winsize = [24, 100]
    buffer = +""
    see = lambda do |word|
      marker = "Ctrl+C Cancel"
      Timeout.timeout(5) { buffer << reader.readpartial(4096) until buffer.include?(marker) || buffer.include?("Next steps") }
      ending = buffer.index(marker) ? buffer.index(marker) + marker.length : buffer.length
      current = buffer.slice!(0, ending)
      raise "Expected screen to show #{word}." unless current.include?(word)

      current
    rescue Errno::EIO
      raise "Setup exited while waiting for #{word}: #{buffer}"
    end
    enter_text = lambda do |label, value|
      value.each_char do |character|
        writer.write(character)
        see.call(label)
      end
      writer.write("\r")
    end
    ["Project name", "framework", "server", "Application container port"].each do |label|
      see.call(label)
      writer.write("\r")
    end
    see.call("Service categories")
    writer.write(" ")
    see.call("Service categories")
    6.times do
      writer.write("\e[B")
      see.call("Service categories")
    end
    writer.write(" ")
    see.call("Service categories")
    writer.write("\r")
    screen = see.call("Database")
    raise "The guide was not placed at the bottom of the terminal." unless screen.match?(/\e\[24;1H +/) && screen.include?("Ctrl+U Back")

    2.times do
      writer.write("\e[A")
      screen = see.call("Database")
    end
    raise "ClickHouse was not offered in the Database picker." unless screen.include?("\e[96mClickHouse")
    writer.write("\r")
    see.call("Real-time messaging")
    writer.write("\x15")
    screen = see.call("Database")
    raise "Back did not restore the selected ClickHouse option." unless screen.include?("\e[96mClickHouse")

    writer.write("\r")
    screen = see.call("Real-time messaging")
    raise "Rails without an AnyCable gem must only offer compatible real-time providers." if screen.include?("AnyCable") ||
      !screen.include?("None") || !screen.include?("Centrifugo") || !screen.include?("Mercure")
    writer.write("\r")
    see.call("Other named services")
    writer.write("\e[B")
    see.call("Other named services")
    writer.write("\r")
    see.call("Service category")
    writer.write("\r")
    screen = see.call("Service provider")
    raise "PostgreSQL was not offered as a named database." unless screen.include?("PostgreSQL")
    writer.write("\r")
    see.call("Instance name")
    enter_text.call("Instance name", "reporting")
    screen = see.call("Other named services")
    raise "Named service was not shown in the menu." unless screen.include?("Manage reporting (PostgreSQL)")
    writer.write("\r")
    ["MongoDB mode", "Silo image", "Build Node.js assets?"].each do |label|
      see.call(label)
      writer.write("\e[B")
      see.call(label)
      writer.write("\r")
    end
    see.call("Container Node.js major version")
    writer.write("\r")
    screen = see.call("Frontend package manager")
    raise "The wizard did not use the detected frontend manager." unless screen.include?("\e[96mpnpm")
    writer.write("\r")
    screen = see.call("Exact package-manager version")
    raise "The declared version did not fill the frontend prompt." unless screen.include?("10.12.1")
    writer.write("\r")
    if RUBY_PLATFORM.include?("linux")
      see.call("Match the host user")
      writer.write("\r")
    end
    see.call("Processes to run")
    writer.write("\e[B")
    see.call("Processes to run")
    writer.write("\r")
    see.call("Process name")
    enter_text.call("Process name", "worker")
    see.call("Process shell command")
    enter_text.call("Process shell command", "bundle exec ruby worker.rb")
    see.call("HTTP or WebSocket traffic")
    writer.write("\e[B")
    see.call("HTTP or WebSocket traffic")
    writer.write("\r")
    see.call("Process container port")
    enter_text.call("Process container port", "8090")
    see.call("Process HTTP role")
    writer.write("\r")
    see.call("Process healthy path")
    enter_text.call("Process healthy path", "/up")
    see.call("Process public URL")
    enter_text.call("Process public URL", "WORKER_URL")
    see.call("Process healthcheck")
    writer.write("\r")
    see.call("Manage worker")
    writer.write("\r")
    see.call("Deploy commands")
    writer.write("\e[B")
    see.call("Deploy commands")
    writer.write("\r")
    see.call("Deploy shell command")
    enter_text.call("Deploy shell command", "bundle check")
    see.call("1. bundle check")
    writer.write("\r")
    see.call("Compose service names")
    writer.write("\e[B")
    see.call("Compose service names")
    writer.write("\r")
    see.call("Compose service name for app")
    enter_text.call("Compose service name for app", "\x7f\x7f\x7fweb")
    see.call("Rename app (web)")
    writer.write("\r")
    screen = see.call("External network (optional)")
    raise "Expected a blank network field." if screen.include?("None")
    writer.write("\r")
    screen = see.call("Publish development ports")
    raise "Missing port controls or process endpoint." unless screen.include?("Space Toggle") && screen.include?("worker:8090")
    writer.write("\e[A")
    see.call("Publish development ports")
    writer.write(" ")
    see.call("Publish development ports")
    writer.write("\r")
    see.call("Development host port for app")
    enter_text.call("Development host port for app", "\x7f\x7f\x7f\x7f0")
    see.call("Development host port for silo-files:9001")
    writer.write("\r")
    see.call("Development host port for worker")
    writer.write("\x15")
    see.call("Development host port for silo-files:9001")
    writer.write("\x15")
    screen = see.call("Development host port for app")
    raise "Back did not preserve the selected host port." unless screen.include?("0\e[96m")
    writer.write("\r")
    see.call("Development host port for silo-files:9001")
    writer.write("\r")
    see.call("Development host port for worker")
    enter_text.call("Development host port for worker", "\x7f\x7f\x7f\x7f0")
    see.call("Publish production ports")
    writer.write("\e[A")
    see.call("Publish production ports")
    writer.write(" ")
    see.call("Publish production ports")
    writer.write("\r")
    see.call("Production host port for worker")
    enter_text.call("Production host port for worker", "\x7f\x7f\x7f\x7f0")
    see.call("Write ship.json and generated files?")
    raise "The wizard wrote files before confirmation." if File.exist?(File.join(root, "ship.json"))
    writer.write("\r")
    summary = see.call("Next steps")
    raise "Expected a styled summary." unless summary.include?("\e[")
    raise "Expected four environment tables with styled key statuses." unless
      %w[.env .env.example .env.production .env.production.example].all? { |file| summary.include?("\e[96m#{file}\e[0m") } &&
      summary.include?("\e[32mAdded")
    _, status = Process.wait2(pid)
    raise "Interactive setup failed (#{status.exitstatus})." unless status.success?
  end

  config = JSON.parse(File.read(File.join(root, "ship.json")))
  raise "Rails was not detected." unless config["framework"] == "rails"
  raise "ClickHouse was not saved as the database." unless config.dig("services", "database") == "clickhouse" && !config["services"].key?("analytics")
  raise "The extra named database was not saved." unless config["additionalServices"] == [
    { "group" => "database", "service" => "mongodb", "name" => "documents" },
    { "group" => "storage", "service" => "silo", "name" => "files" },
    { "group" => "database", "service" => "postgres", "name" => "reporting" }
  ]
  raise "The service variants or frontend settings were not saved." unless
    config.values_at("mongodbMode", "siloImage", "nodeAssets", "node", "packageManager", "packageManagerVersion") ==
      ["standalone", "distroless", true, "24", "pnpm", "10.12.1"]
  raise "Empty network was saved." if config.key?("externalNetwork")
  raise "The Compose service name was not saved." unless config["serviceNames"] == { "app" => "web" }
  raise "The deploy command was not saved." unless config["deployCommands"] == ["bundle check"]
  raise "The HTTP process was not saved." unless config.dig("processes", "worker") == {
    "command" => "bundle exec ruby worker.rb",
    "http" => { "port" => 8090, "role" => "websocket", "health" => "/up", "urlSetting" => "WORKER_URL" }
  }
  raise "The ports were not saved per environment." unless config["portPublishing"] == {
    "development" => ["app:3000", "silo-files:9001", "worker:8090"], "production" => ["worker:8090"]
  }
  raise "Host port settings were not copied to the correct files." unless
    File.read(File.join(root, ".env")).include?('APP_PORT="0"') &&
    File.read(File.join(root, ".env.production")).include?('WORKER_HOST_PORT_8090="0"') &&
    File.read(File.join(root, ".env.production.example")).lines.include?("WORKER_URL=\n")
  dev = YAML.safe_load_file(File.join(root, "docker-compose.generated.yml"), aliases: true)
  prod = YAML.safe_load_file(File.join(root, "docker-compose.production.generated.yml"), aliases: true)
  raise "Development and production publish different addresses." unless
    dev.dig("services", "worker", "ports", 0, "host_ip") == "127.0.0.1" &&
    !prod.dig("services", "worker", "ports", 0).key?("host_ip")
  paths = %w[ship.json .env .env.production docker-compose.generated.yml docker-compose.production.generated.yml]
  saved = paths.to_h { |path| [path, File.binread(File.join(root, path))] }
  _, error, status = Open3.capture3(RbConfig.ruby, executive, "-C", root, "init", "--defaults")
  raise error unless status.success?
  raise "A default rerun changed the stored wizard selections." unless saved.all? do |path, content|
    File.binread(File.join(root, path)) == content
  end
end

puts "Ruby Ship terminal navigation, styling, and setup passed."
