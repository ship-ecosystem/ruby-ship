require_relative "terminal"

module Ship
  class Setup
    FRAMEWORK_LABELS = Application::FRAMEWORKS
    attr_reader :data

    def initialize(root, terminal, options)
      @root, @terminal, @options = root, terminal, options
      prior = Config.read(root, required: false)
      prior = {} if options[:force] && !prior.keys.all? { |key| Config::KEYS.include?(key) }
      @data = { "$schema" => Config::SCHEMA, "name" => Config.name_for(root) }.merge(prior, options[:config])
      @data["services"] = prior.fetch("services", {}).merge(options[:services]).reject { |_, provider| provider == "none" }
      @data["additionalServices"] = prior.fetch("additionalServices", []).reject { |entry| options[:remove].include?(entry["name"]) } + options[:additional]
      detected = Application.new(Config.new(root, data))
      data["framework"] ||= detected.framework
      data["server"] ||= detected.gem?("puma") || !detected.gem?("falcon") ? "puma" : "falcon"
      data["nodeAssets"] = detected.node? unless data.key?("nodeAssets") || !detected.node?
      database = detected.gem?("sqlite3") && detected.framework == "rails" ? "sqlite" : nil
      data["services"]["database"] ||= database unless options[:services].key?("database") || database.nil? || prior.key?("services")
      @workers = detected.workers
    end

    def run
      if @terminal.interactive? && !@options[:defaults]
        @terminal.screen { walk(steps) }
      end
      data.delete("additionalServices") if data["additionalServices"].empty?
      data.delete("services") if data["services"].empty?
      data.delete("externalNetwork") if data.key?("externalNetwork") && Array(data["externalNetwork"]).empty?
      config = Config.new(@root, data)
      project = Project.new(config)
      changes = project.regenerate(write_config: true)
      summary(project, changes)
    end

    private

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
      Services::GROUPS.each do |group, label|
        next if @options[:services].key?(group)

        providers = Services::CATALOG.filter_map { |key, info| [key, info["label"]] if info["group"] == group }
        next if providers.empty?

        prompts << [label, [[nil, "None"], *providers], -> { data["services"][group] }, ->(selected) {
          selected ? data["services"][group] = selected : data["services"].delete(group)
        }]
      end
      @workers.each do |name, command|
        prompts << ["Enable the #{name} worker?", [[false, "No"], [true, "Yes"]],
          -> { data.fetch("processes", {}).key?(name) },
          ->(enabled) { enabled ? (data["processes"] ||= {})[name] ||= command : data.fetch("processes", {}).delete(name) }]
      end
      if !@options[:config].key?("externalNetwork")
        prompts << ["External network (optional)", nil, -> { Array(data["externalNetwork"]).join(", ") },
          ->(value) { data["externalNetwork"] = value.split(",").map(&:strip) },
          ->(value) { value.empty? || value.split(",", -1).all? { |name| Config::NETWORK.match?(name.strip) } }]
      end
      prompts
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
      term.table([["ship up", "Start the development environment"],
                  ["ship check", "Validate your configuration"],
                  ["ship logs --follow", "Watch the service logs"]])
      0
    end
  end
end
