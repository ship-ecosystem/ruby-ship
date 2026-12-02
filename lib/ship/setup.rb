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
      @data["services"] = prior.fetch("services", {}).merge(options[:services]).reject { |_, provider| provider == "none" }
      @data["additionalServices"] = prior.fetch("additionalServices", []).reject { |entry| options[:remove].include?(entry["name"]) } + options[:additional]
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
      data.delete("additionalServices") if data["additionalServices"].empty?
      data.delete("services") if data["services"].empty?
      data.delete("processes") if data["processes"].empty?
      data.delete("externalNetwork") if data.key?("externalNetwork") && Array(data["externalNetwork"]).empty?
      config = Config.new(@root, data)
      project = Project.new(config)
      changes = project.regenerate(write_config: true)
      summary(project, changes)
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
      groups = Services::GROUPS.merge(@catalog.values.to_h { |entry| [entry["group"], Services::GROUPS.fetch(entry["group"], entry["group"].capitalize)] })
      groups.each do |group, label|
        next if @options[:services].key?(group)

        prompts << [label, -> { service_options(group) }, -> { data["services"][group] }, ->(selected) {
          selected ? data["services"][group] = selected : data["services"].delete(group)
        }]
      end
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

    def service_options(group)
      providers = @catalog.filter_map do |key, info|
        next if info["group"] != group || (key == "anycable" && !@application.anycable_available?)

        missing = @application.missing_database_gem(key) if group == "database"
        [key, missing ? "#{info["label"]} (requires #{missing})" : info["label"]]
      end
      [[nil, "None"], *providers]
    end

    def walk(prompts)
      index = 0
      while index < prompts.length
        prompt, options, current, set, validate = prompts[index]
        options = options.call if options.respond_to?(:call)
        value = @terminal.question(prompt, options, current.call, back: index.positive?, validate: validate)
        if value == :back
          index -= 1
        else
          set.call(value)
          index += 1
        end
      end
    end

    def summary(project, changes)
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
      removed += @prior.fetch("additionalServices", []).reject { |entry| data.fetch("additionalServices", []).include?(entry) }.map { |entry| entry["name"] }
      term.table(removed.uniq.map { |name| [name, "Removed", :error] })
      unless project.config.processes.empty?
        term.section("Processes")
        term.table(project.config.processes.keys.map { |name| [name, "Enabled", :ok] })
      end
      term.section("Files")
      if changes.empty?
        term.status("All generated files are current.", :muted)
      else
        term.table(changes.map { |file, action| [file, action, action == "Created" ? :ok : :warning] })
      end
      unless project.production.settings.select { |_, setting| setting["required"] }.empty?
        term.status("Set production credentials in .env.production before deployment.", :warning)
      end
      term.section("Next steps")
      next_steps = [["ship up", "Start the development environment"]]
      next_steps << ["ship rails db:prepare", "Prepare the Rails databases"] if project.app.framework == "rails" && project.app.gem?("activerecord")
      next_steps << ["ship db clickhouse", "Open the analytics console"] if project.config.services["analytics"] == "clickhouse"
      next_steps.concat([["ship check", "Validate your configuration"], ["ship logs --follow", "Watch the service logs"]])
      term.table(next_steps)
      0
    end
  end
end
