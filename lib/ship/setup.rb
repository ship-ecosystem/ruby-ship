require_relative "terminal"

module Ship
  class Setup
    FRAMEWORK_LABELS = Application::FRAMEWORKS
    attr_reader :data

    def initialize(root, terminal, options)
      @root, @terminal, @options = root, terminal, options
      prior = read_existing(root, options[:force])
      prior = {} if options[:force] && !prior.keys.all? { |key| Config::KEYS.include?(key) }
      @data = { "$schema" => Config::SCHEMA, "name" => Config.name_for(root) }.merge(prior, options[:config])
      selections = prior.fetch("services", {}).dup
      if selections["analytics"] == "clickhouse" && !selections.key?("database") && !options[:services].key?("analytics")
        selections["database"] = selections.delete("analytics")
      end
      @data["services"] = selections.merge(options[:services]).reject { |_, provider| provider == "none" }
      instances = prior.fetch("additionalServices", []).reject { |entry| options[:remove].include?(entry["name"]) } + options[:additional]
      @data["additionalServices"] = instances.map do |entry|
        entry["group"] == "analytics" && entry["service"] == "clickhouse" ? entry.merge("group" => "database") : entry
      end
      @data["processes"] = prior.fetch("processes", {}).reject { |key, _| options[:remove_processes].include?(key) }.merge(options[:processes])
      @data["deployCommands"] = options[:deploy] if options.key?(:deploy)
      @data.delete("externalNetwork") if options[:clear_networks]
      detected = Application.new(Config.new(root, data))
      @application = detected
      data["framework"] ||= detected.framework
      data["server"] ||= detected.gem?("puma") || !detected.gem?("falcon") ? "puma" : "falcon"
      data["nodeAssets"] = detected.node? unless data.key?("nodeAssets") || !detected.node?
      database = detected.gem?("sqlite3") && detected.framework == "rails" ? "sqlite" : nil
      data["services"]["database"] ||= database unless options[:services].key?("database") || database.nil? || prior.key?("services")
      @workers = detected.workers
      @catalog = Services::CATALOG.merge(Extensions.new(detected.config).services)
      @prior = prior
    end

    def run
      if @terminal.interactive? && !@options[:defaults]
        @terminal.screen { walk(steps) }
      end
      if data["services"]["database"] == "clickhouse" && data["services"]["analytics"] == "clickhouse"
        data["services"].delete("analytics")
      end
      remove_stale_service_references
      data.delete("additionalServices") if data["additionalServices"].empty?
      data.delete("services") if data["services"].empty?
      data.delete("processes") if data["processes"].empty?
      data.delete("externalNetwork") if data.key?("externalNetwork") && Array(data["externalNetwork"]).empty?
      config = Config.new(@root, data)
      project = Project.new(config)
      environment = {}
      changes = project.regenerate(write_config: true, environment_report: environment)
      summary(project, changes, environment)
    end

    private

    def read_existing(root, force)
      Config.read(root, required: false)
    rescue Error
      raise unless force
      {}
    end

    def steps
      prompts = []
      if !@options[:config].key?("framework")
        prompts << [
          "Application framework", FRAMEWORK_LABELS.to_a, -> { data["framework"] }, ->(value) { data["framework"] = value }
        ]
      end
      if !@options[:config].key?("server")
        prompts << [
          "Application server",
          -> { Application::SERVERS.reject { |key, _| key == "thruster" && data["framework"] != "rails" }.to_a },
          -> { data["server"] }, ->(value) { data["server"] = value }
        ]
      end
      service_groups.each do |group, label|
        next if @options[:services].key?(group)

        prompts << [label, -> { service_options(group) }, -> { data["services"][group] }, ->(selected) {
          selected ? data["services"][group] = selected : data["services"].delete(group)
        }]
      end
      prompts << ["Other named services", -> { named_service_options }, -> { :done }, method(:manage_named_services)]
      @workers.each do |name, command|
        prompts << ["Enable the #{name} worker?", [[false, "No"], [true, "Yes"]],
          -> { data.fetch("processes", {}).key?(name) },
          ->(enabled) { enabled ? (data["processes"] ||= {})[name] ||= command : data.fetch("processes", {}).delete(name) }]
      end
      if !@options[:config].key?("externalNetwork") && !@options[:clear_networks]
        prompts << ["External network (optional)", nil, -> { Array(data["externalNetwork"]).join(", ") },
          ->(value) { data["externalNetwork"] = value.split(",").map(&:strip) },
          ->(value) { value.empty? || value.split(",", -1).all? { |name| Config::NETWORK.match?(name.strip) } }]
      end
      prompts
    end

    def service_groups
      groups = @catalog.values.map { |entry| entry["group"] }.uniq
      Services::GROUPS.merge(groups.to_h { |group| [group, Services::GROUPS.fetch(group, group.capitalize)] })
    end

    def providers(group, named: false)
      @catalog.filter_map do |key, info|
        next if info["group"] != group || (key == "anycable" && !@application.anycable_available?)
        next if named && !info["named"]

        missing = @application.missing_database_gem(key) if group == "database" && !named
        [key, missing ? "#{info["label"]} (requires #{missing})" : info["label"]]
      end
    end

    def service_options(group) = [[nil, "None"], *providers(group)]

    def named_service_options
      options = [[:done, "Continue"], [:add, "Add a named service"]]
      options.concat(data["additionalServices"].map do |entry|
        [entry["name"], "Manage #{entry['name']} (#{@catalog.fetch(entry['service'], {}).fetch('label', entry['service'])})"]
      end)
      options << [:legacy_clickhouse, "Manage ClickHouse (existing standalone service)"] if data["services"]["analytics"] == "clickhouse"
      options
    end

    def manage_named_services(choice)
      return if choice == :done

      if choice == :add
        add_named_service
      else
        label = choice == :legacy_clickhouse ? "ClickHouse" : choice
        remove = @terminal.question("Remove #{label}?", [[false, "Keep"], [true, "Remove"]], false, back: true)
        if remove == true
          if choice == :legacy_clickhouse
            data["services"].delete("analytics")
          else
            data["additionalServices"].reject! { |entry| entry["name"] == choice }
          end
        end
      end
      :stay
    end

    def add_named_service
      groups = service_groups.select { |group, _| providers(group, named: true).any? }
      draft = { "group" => groups.keys.first }
      prompts = [
        ["Service category", groups.to_a, -> { draft["group"] }, ->(group) {
          draft.delete("service") if draft["group"] != group
          draft["group"] = group
        }],
        ["Service provider", -> { providers(draft["group"], named: true) }, -> { draft["service"] },
          ->(service) { draft["service"] = service }],
        ["Instance name (environment prefix)", nil, -> { draft["name"] }, ->(name) { draft["name"] = name },
          ->(name) { Config::INSTANCE_NAME.match?(name) && data["additionalServices"].none? { |entry| entry["name"] == name } }]
      ]
      data["additionalServices"] << draft unless walk(prompts, back_out: true) == :back
    end

    def remove_stale_service_references
      resources = ->(config) do
        config.fetch("services", {}).values + config.fetch("processes", {}).keys +
          config.fetch("additionalServices", []).map { |entry| "#{entry['service']}-#{entry['name']}" }
      end
      removed = resources.call(@prior) - resources.call(data)
      return if removed.empty?

      names = data.fetch("serviceNames", {})
      aliases = removed.filter_map { |name| names.delete(name) }
      data.fetch("portPublishing", {}).each_value do |ports|
        ports.reject! { |port| (removed + aliases).include?(port.split(":", 2).first) }
      end
    end

    def walk(prompts, back_out: false)
      index = 0
      while index < prompts.length
        prompt, options, current, set, validate = prompts[index]
        options = options.call if options.respond_to?(:call)
        value = @terminal.question(prompt, options, current.call, back: index.positive? || back_out, validate: validate)
        if value == :back
          return :back if index.zero?

          index -= 1
        else
          index += 1 unless set.call(value) == :stay
        end
      end
    end

    def summary(project, changes, environment)
      term = @terminal
      term.title("Ruby Ship")
      term.status("Project configured")
      term.section("Application")
      term.table([["Project", project.config.name], ["Framework", FRAMEWORK_LABELS.fetch(project.app.framework)],
        ["Ruby", project.app.ruby], ["Bundler", project.app.bundler], ["Server", Application::SERVERS.fetch(project.config.server)],
        ["Port", project.config.port.to_s], ["Node assets", project.app.node? ? "Enabled" : "Disabled"]])
      unless project.services.instances.empty?
        term.section("Services")
        term.table(project.services.instances.map { |entry| [entry.host, entry.label] })
      end
      removed = @prior.fetch("services", {}).values - data.fetch("services", {}).values
      named = data.fetch("additionalServices", []).map { |entry| entry["name"] }
      removed += @prior.fetch("additionalServices", []).map { |entry| entry["name"] } - named
      term.table(removed.uniq.map { |name| [name, "Removed", :error] })
      unless project.config.processes.empty?
        term.section("Processes")
        term.table(project.config.processes.keys.map { |name| [name, "Enabled", :ok] })
      end
      term.section("Project files")
      generated = changes.reject { |file, _| EnvironmentFiles::FILES.key?(file) }
      if generated.empty?
        term.status("All generated files are current.", :muted)
      else
        term.table(generated.map { |file, action| [file, action, action == "Created" ? :ok : :warning] })
      end
      environment_summary(environment, changes)
      if environment.fetch(".env.production").any? { |_, value, purpose, _| value == "—" && purpose.end_with?(" · Required") }
        term.status("Set production credentials in .env.production before deployment.", :warning)
      end
      term.section("Next steps")
      next_steps = [["ship up", "Start the development environment"]]
      next_steps << ["ship rails db:prepare", "Prepare the Rails databases"] if project.app.framework == "rails" && project.app.gem?("activerecord")
      project.services.instances.select { |entry| entry.key == "clickhouse" }.each do |entry|
        next_steps << ["ship db #{entry.name || 'clickhouse'}", "Open the ClickHouse console"]
      end
      next_steps.concat([["ship check", "Validate your configuration"], ["ship logs --follow", "Watch the service logs"]])
      term.table(next_steps)
      0
    end

    def environment_summary(environment, changes)
      @terminal.section("Environment files")
      colors = { "Added" => :ok, "Updated" => :warning, "Removed" => :error, "Unchanged" => :muted }
      EnvironmentFiles::FILES.each do |filename, purpose|
        state = changes.fetch(filename, "Unchanged")
        @terminal.output.puts
        @terminal.output.puts("  #{@terminal.paint(filename, :title)}  #{purpose}  #{@terminal.paint(state, state == 'Created' ? :ok : colors.fetch(state))}")
        rows = environment.fetch(filename)
        if rows.empty?
          @terminal.output.puts("  #{@terminal.paint('No settings', :muted)}")
        else
          @terminal.grid(%w[Setting Value Source Status], rows.map do |key, value, source, status|
            [[key, :key], [value, :value], [source, :muted], [status, colors.fetch(status)]]
          end)
        end
      end
    end
  end
end
