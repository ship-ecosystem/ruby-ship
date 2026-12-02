require "optparse"
require_relative "setup"
require_relative "docker"

module Ship
  class CLI
    COMMANDS = {
      "Project setup" => {
        "init" => "Configure a Ruby project and generate its Docker stack",
        "package-manager" => "Select the package manager for JavaScript assets"
      },
      "Development" => {
        "up" => "Build and start the development stack", "down" => "Stop the development stack",
        "ps" => "Show running services", "run" => "Run a command in a disposable container",
        "exec" => "Run a command in a running service", "shell" => "Open a service shell",
        "logs" => "Read or follow service logs", "db" => "Open a database client",
        "bundle" => "Run Bundler inside the app container", "ruby" => "Run Ruby inside the app container",
        "rake" => "Run a Rake task", "npm" => "Run npm inside the Node service",
        "pnpm" => "Run pnpm inside the Node service", "yarn" => "Run Yarn inside the Node service",
        "bun" => "Run Bun inside the Node service", "test" => "Run the project test suite"
      },
      "Troubleshooting" => { "check" => "Validate project settings", "doctor" => "Inspect Docker and the development stack" },
      "Production" => { "build" => "Build the production images", "release" => "Export a portable production release" },
      "Command-line tools" => { "help" => "Show command help", "--version" => "Show the Ruby Ship version" }
    }.freeze
    USAGE = {
      "init" => "[--defaults] [--framework KEY] [--server KEY] [--database KEY] [--add GROUP:KEY:NAME]",
      "package-manager" => "npm|pnpm|yarn|bun [VERSION]",
      "up" => "[--verbose] [--no-build] [--wait-timeout SECONDS]",
      "down" => "[--volumes] [OPTIONS]", "ps" => "[OPTIONS]", "run" => "[--verbose] [-e KEY=VALUE] [--] COMMAND [ARGS…]",
      "exec" => "SERVICE COMMAND [ARGS…]", "shell" => "[SERVICE]", "logs" => "[-f] [--tail N] [SERVICE…]",
      "db" => "[INSTANCE]", "check" => "[--json] [--compose]", "doctor" => "[--json]",
      "build" => "[--verbose] [--platform OS/ARCH]", "release" => "TAG [--verbose] [--no-env] [--force] [--platform OS/ARCH]"
    }.freeze

    def initialize(terminal: Terminal.new, root: Dir.pwd)
      @terminal, @root = terminal, File.expand_path(root)
    end

    def run(arguments)
      args = arguments.dup
      @verbose_builds = false
      while %w[--root -C --verbose -v].include?(args.first)
        if %w[--verbose -v].include?(args.shift)
          @verbose_builds = true
        else
          @root = File.expand_path(args.shift || raise(Error, "--root requires a directory."), @root)
        end
      end
      command = args.shift || "help"
      return version if %w[--version -V version].include?(command)
      return help(args.first) if %w[-h --help help].include?(command)
      return help(command) if USAGE.key?(command) && %w[--help -h].include?(args.first)

      case command
      when "init" then init(args)
      when "package-manager" then package_manager(args)
      when "check", "doctor" then inspect_project(command, args)
      when "up" then up(args)
      when "build", "release" then production(command, args)
      else development(command, args)
      end
    rescue Terminal::Cancelled
      @terminal.status("Setup cancelled.", :muted)
      130
    rescue Interrupt
      130
    rescue OptionParser::ParseError, Error, Errno::EACCES, Errno::ENOTDIR => error
      @terminal.error.puts("#{@terminal.paint('Error', :error)}  #{error.message}")
      1
    end

    private

    def version
      @terminal.output.puts(Ship::VERSION)
      0
    end

    def help(command = nil)
      descriptions = COMMANDS.values.reduce({}, :merge).merge("rails" => "Run the Rails command line", "hanami" => "Run the Hanami command line")
      @terminal.title("Ruby Ship #{Ship::VERSION}")
      if command
        description = descriptions[command] || raise(Error, "Unknown command #{command.inspect}.")
        @terminal.table([["Usage", "ship #{command} #{USAGE.fetch(command, '[ARGS…]')}".rstrip], ["Purpose", description]])
        if command == "init"
          @terminal.section("Configuration")
          @terminal.table([
            ["--defaults", "Use the detected and supplied options without prompting"],
            ["--service GROUP=KEY", "Select a provider or use none to clear it"],
            ["--add GROUP:KEY:NAME", "Add a named service instance"],
            ["--remove NAME", "Remove a named service instance"],
            ["--process NAME=COMMAND", "Add a worker, scheduler, or server"],
            ["--process-definition NAME=JSON", "Set a process with HTTP or health metadata"],
            ["--external-network NAME", "Attach HTTP endpoints to an existing network"],
            ["--publish-development SERVICE:PORT", "Select development host ports"],
            ["--publish-production SERVICE:PORT", "Select production host ports"],
            ["--publish-ports", "Publish the app port in production"]
          ])
        end
      else
        @terminal.table([["Usage", "ship [-C DIRECTORY] [--verbose] COMMAND [ARGS…]"],
                         ["-v, --verbose", "Stream image build output"]])
        commands = COMMANDS.transform_values(&:dup)
        data = Config.read(@root, required: false)
        framework = Application.new(Config.new(@root, data)).framework
        commands["Development"][framework] = descriptions.fetch(framework) if %w[rails hanami].include?(framework)
        commands.each do |section, lines|
          @terminal.section(section)
          @terminal.table(lines.to_a)
        end
      end
      0
    rescue Error => error
      raise if command || !File.exist?(File.join(@root, "ship.json"))

      COMMANDS.each do |section, lines|
        @terminal.section(section)
        @terminal.table(lines.to_a)
      end
      @terminal.status(error.message, :warning)
      0
    end

    def init(args)
      options = { config: {}, services: {}, additional: [], remove: [], processes: {}, remove_processes: [], publish: {} }
      parser = OptionParser.new do |cli|
        cli.on("-n", "--defaults", "--no-interaction") { options[:defaults] = true }
        cli.on("--force") { options[:force] = true }
        %w[framework server name node].each { |key| cli.on("--#{key} VALUE", String) { |value| options[:config][key] = value } }
        cli.on("--port NUMBER", Integer) { |value| options[:config]["port"] = value }
        cli.on("--[no-]node-assets") { |value| options[:config]["nodeAssets"] = value }
        cli.on("--[no-]host-user") { |value| options[:config]["hostUser"] = value }
        cli.on("--[no-]publish-ports") { |value| options[:config]["publishPorts"] = value }
        %w[development production].each do |environment|
          cli.on("--publish-#{environment} SERVICE:PORT", String) do |value|
            explicit = (options[:publish][environment] ||= [])
            value == "none" ? explicit.clear : explicit.concat(value.split(",").map(&:strip)).uniq!
          end
        end
        cli.on("--package-manager NAME", String) { |value| options[:config]["packageManager"] = value }
        cli.on("--package-manager-version VERSION", String) { |value| options[:config]["packageManagerVersion"] = value }
        cli.on("--external-network NAMES", Array) { |value| options[:config]["externalNetwork"] = value unless value.empty? }
        cli.on("--no-network") { options[:clear_networks] = true }
        cli.on("--mongodb-mode MODE", String) { |value| options[:config]["mongodbMode"] = value }
        cli.on("--silo-image IMAGE", String) { |value| options[:config]["siloImage"] = value }
        Services::GROUPS.keys.each do |group|
          cli.on("--#{group} PROVIDER", String) { |key| options[:services][group] = key }
        end
        cli.on("--analytics PROVIDER", String) { |key| options[:services]["analytics"] = key }
        cli.on("--service GROUP=KEY", String) do |value|
          group, key = value.split("=", 2)
          raise Error, "--service needs GROUP=KEY." if group.empty? || !key || key.empty?

          options[:services][group] = key
        end
        cli.on("--add GROUP:KEY:NAME", String) do |value|
          group, key, name = value.split(":", 3)
          options[:additional] << { "group" => group, "service" => key, "name" => name }
        end
        cli.on("--remove INSTANCE", String) { |value| options[:remove] << value }
        cli.on("--process NAME=COMMAND", String) do |value|
          name, command = value.split("=", 2)
          raise Error, "--process needs NAME=COMMAND." unless command

          options[:processes][name] = command
        end
        cli.on("--process-definition NAME=JSON", String) do |value|
          name, definition = value.split("=", 2)
          raise Error, "--process-definition needs NAME=JSON." unless definition

          begin
            options[:processes][name] = JSON.parse(definition)
          rescue JSON::ParserError
            raise Error, "Invalid JSON for process #{name.inspect}."
          end
        end
        cli.on("--remove-process NAME", String) { |value| options[:remove_processes] << value }
        cli.on("--deploy-command COMMAND", String) { |value| (options[:deploy] ||= []) << value }
        cli.on("--no-deploy-commands") { options[:deploy] = [] }
      end
      parser.parse!(args)
      raise Error, "Unexpected setup arguments #{args.join(' ')}." unless args.empty?

      Setup.new(@root, @terminal, options).run
    end

    def project
      @project ||= Project.new(Config.new(@root, Config.read(@root)))
    end

    def docker = Docker.new(project)

    def prepare
      project.regenerate
    end

    def up(args)
      build = true
      timeout = 180
      OptionParser.new do |cli|
        cli.on("--no-build") { build = false }
        cli.on("-v", "--verbose") { @verbose_builds = true }
        cli.on("--wait-timeout SECONDS", Integer) { |value| timeout = value }
      end.parse!(args)
      raise Error, "Unexpected arguments to up." unless args.empty? && timeout.positive?

      prepare
      @terminal.title("Starting #{project.config.name}")
      return start_stack(docker, timeout) unless build

      with_development_images { |prepared| start_stack(prepared, timeout) }
    end

    def start_stack(prepared, timeout)
      status = prepared.compose("up", "--no-build", "-d", "--wait", "--wait-timeout", timeout.to_s)
      if status.zero?
        @terminal.status("Development stack is ready.")
        @terminal.table(project.development.http.filter_map do |entry|
          host = entry.fetch("service")
          output, _, ok = docker.read_compose("port", host, entry.fetch("port").to_s)
          [host, "http://#{output.strip.lines.first.to_s.strip}"] if ok && !output.strip.empty?
        end)
      else
        @terminal.status("Check startup with ship logs and ship doctor.", :warning)
      end
      status
    end

    def development(command, args)
      supported = COMMANDS["Development"].keys + %w[rails hanami]
      raise Error, "Unknown command #{command.inspect}. Run ship help." unless supported.include?(command)

      case command
      when "down", "ps"
        prepare unless project.app.file?(project.development.filename)
        docker.compose(command, *args)
      when "logs"
        prepare unless project.app.file?(project.development.filename)
        @terminal.title("#{project.config.name} · Logs") if @terminal.interactive?
        docker.compose("logs", *args)
      when "run"
        flags = []
        while %w[-e --env --verbose -v].include?(args.first) || args.first&.start_with?("--env=")
          flag = args.shift
          if %w[--verbose -v].include?(flag)
            @verbose_builds = true
            next
          end
          flags << flag
          flags << (args.shift || raise(Error, "#{flag} requires a value.")) unless flag.include?("=")
        end
        args.shift if args.first == "--"
        raise Error, "Provide a command to ship run." if args.empty?

        prepare
        run_once(project.config.app, *args, flags: flags, rebuild: true)
      when "exec"
        service, *argv = args
        raise Error, "Usage: ship exec SERVICE COMMAND [ARGS…]" if argv.empty?

        prepare unless project.app.file?(project.development.filename)
        exec_service(service, *argv)
      when "shell"
        raise Error, "Usage: ship shell [SERVICE]" if args.length > 1

        prepare unless project.app.file?(project.development.filename)
        exec_service(args.first || project.config.app, "sh")
      when "db" then database(args)
      when "test" then test_suite(args)
      when "npm", "pnpm", "yarn", "bun" then frontend(command, args)
      else proxy(command, args)
      end
    end

    def tty = @terminal.interactive? ? [] : ["-T"]

    def with_development_images(*targets, rebuild: true, &action)
      docker.with_development_images(*targets, terminal: @terminal, verbose: @verbose_builds, rebuild: rebuild, &action)
    end

    def run_once(service, *command, flags: [], rebuild: false)
      with_development_images(service, rebuild: rebuild) do |prepared|
        prepared.compose("run", "--rm", *tty, *flags, service, *command)
      end
    end

    def exec_service(service, *command)
      command = project.app.exec_command(command) if service == project.config.app
      docker.compose("exec", *tty, service, *command)
    end

    def database(args)
      raise Error, "Usage: ship db [INSTANCE]" if args.length > 1

      prepare unless project.app.file?(project.development.filename)
      name = args.first
      entry = project.services.database(name)
      entry ||= project.services.instances.find { |service| service.key == name && service.name.nil? } if name
      raise Error, "No matching database. Run ship init to select one." unless entry
      if entry.key == "sqlite"
        return docker.compose("exec", *tty, project.config.app, "sh", "-c", 'exec sqlite3 "$SHIP_SQLITE_PATH"')
      end

      command = entry.model(false, project.config)["shell"]
      raise Error, "#{entry.label} has no database console." unless command

      docker.compose("exec", *tty, entry.host, *command)
    end

    def proxy(command, args)
      prefix = project.app.console[command]
      raise Error, "#{command} is unavailable for this framework." unless prefix

      prepare unless command == "bundle" && project.app.file?(project.development.filename)
      running, _, ok = docker.read_compose("ps", "--status", "running", "-q", project.config.app)
      if ok && !running.strip.empty?
        exec_service(project.config.app, *prefix, *args)
      else
        run_once(project.config.app, *prefix, *args)
      end
    end

    def frontend(command, args)
      entry = project.services.instances.find { |service| service.key == "node" }
      raise Error, "Select Node.js with ship init --frontend node." unless entry || project.app.node?

      prepare
      service = entry ? entry.host : project.config.app
      running, _, ok = docker.read_compose("ps", "--status", "running", "-q", service)
      if ok && !running.strip.empty?
        exec_service(service, command, *args)
      else
        run_once(service, command, *args)
      end
    end

    def package_manager(args)
      manager, version, extra = args
      raise Error, "Usage: ship package-manager npm|pnpm|yarn|bun [VERSION]" unless %w[npm pnpm yarn bun].include?(manager) && !extra

      data = project.config.data.merge("packageManager" => manager)
      version ? data["packageManagerVersion"] = version : data.delete("packageManagerVersion")
      changed = Project.new(Config.new(project.root, data)).regenerate(write_config: true)
      @terminal.title("Frontend package manager")
      @terminal.table([["Manager", manager], *changed.map { |file, action| [file, action, :warning] }])
      0
    end

    def test_suite(args)
      prepare
      browser = project.services.instances.find { |entry| entry.key == "cypress" }
      if browser
        status = with_development_images(project.config.app, rebuild: false) do |prepared|
          prepared.compose("up", "--no-build", "-d", "--wait", project.config.app)
        end
        return status unless status.zero?

        run_once(browser.host, "run", *args, flags: ["--entrypoint", "cypress"])
      elsif project.app.framework == "rails"
        run_once(project.config.app, *project.app.console.fetch("rails"), "test", *args, flags: ["-e", "RAILS_ENV=test"])
      else
        run_once(project.config.app, "bundle", "exec", "rake", "test", *args, flags: ["-e", "#{project.app.env_name}=test"])
      end
    end

    def inspect_project(command, args)
      options = {}
      OptionParser.new do |cli|
        cli.on("--json") { options[:json] = true }
        cli.on("--compose") { options[:compose] = true } if command == "check"
      end.parse!(args)
      raise Error, "Unexpected diagnostic arguments." unless args.empty?

      rows = diagnostics(command, options)
      if options[:json]
        @terminal.output.puts(JSON.pretty_generate({ "ok" => rows.none? { |_, _, kind| kind == :error },
          "checks" => rows.map { |name, message, kind| { "name" => name, "message" => message, "status" => kind.to_s } } }))
      else
        @terminal.title(command == "doctor" ? "Ruby Ship Doctor" : "Ruby Ship Check")
        @terminal.table(rows)
        if rows.any? { |_, _, kind| kind == :error }
          @terminal.status("Resolve the issues above.", :error)
        else
          @terminal.status(command == "doctor" ? "Diagnostics complete." : "Configuration is valid.")
        end
      end
      rows.any? { |_, _, kind| kind == :error } ? 1 : 0
    end

    def diagnostics(command, options)
      issues = project.check
      rows = issues.empty? ? [["Configuration", "Valid", :ok]] : issues.map { |message| ["Configuration", message, :error] }
      return rows unless command == "doctor" || options[:compose]

      version, error, ok = docker.capture("docker", "compose", "version", "--short")
      rows << ["Docker Compose", ok ? version.strip : error.strip, ok ? :ok : :error]
      if command == "doctor" && ok
        version, error, available = docker.capture("docker", "info", "--format", "{{.ServerVersion}}")
        rows << ["Docker daemon", available ? version.strip : error.strip, available ? :ok : :error]
      end
      if project.app.file?(project.development.filename) && ok
        _, error, valid = docker.read_compose("config", "--quiet")
        rows << ["Development stack", valid ? "Valid" : error.strip, valid ? :ok : :error]
        if command == "doctor" && valid && available
          services, error, running = docker.read_compose("ps", "--format", "json")
          statuses = services.lines.filter_map do |line|
            value = JSON.parse(line)
            [value].flatten
          rescue JSON::ParserError
            nil
          end.flatten
          rows << ["Services", running ? (statuses.empty? ? "Stopped" : "#{statuses.length} listed") : error.strip, running ? :muted : :warning]
          statuses.each { |value| rows << [value.fetch("Service"), [value["State"], value["Health"]].reject { |field| field.to_s.empty? }.join(" · "), value["Health"] == "unhealthy" ? :error : :ok] }
        end
      elsif ok
        rows << ["Development stack", "Run ship init to generate the stack.", :warning]
      end
      rows
    rescue Error => error
      error.message.lines.map { |line| ["Configuration", line.strip, :error] }
    end

    def production(command, args)
      require_relative "release"
      Release.new(project, @terminal).run(command, args, verbose: @verbose_builds)
    end
  end
end
