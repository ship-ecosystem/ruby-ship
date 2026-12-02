require_relative "config"

module Ship
  class Services
    GROUPS = {
      "database" => "Database", "cache" => "Cache",
      "broker" => "Message broker", "mail" => "Local mail", "storage" => "Object storage",
      "search" => "Search", "broadcasting" => "Real-time messaging", "testing" => "Browser testing",
      "frontend" => "Frontend tooling"
    }.freeze
    CATALOG = JSON.parse(File.read(File.join(Config::ROOT, "templates/services.json"))).merge(
      "sqlite" => { "group" => "database", "label" => "SQLite (in-process)", "named" => false },
      "node" => { "group" => "frontend", "label" => "Node.js (Vite HMR)", "named" => false }
    ).freeze

    Instance = Struct.new(:key, :name, :host, :definition, keyword_init: true) do
      def resource = name ? "#{key}-#{name}" : key
      def prefix = name ? "#{name.upcase}_" : ""
      def group = definition.fetch("group")
      def label = definition.fetch("label")

      def model(production, config)
        raw = definition[production ? "production" : "development"]
        return {} unless raw

        model = substitute(raw, config)
        if key == "silo" && config.data["siloImage"] == "distroless"
          model["compose"]["image"] += "-distroless"
        end
        if key == "mongodb"
          service = model.fetch("compose")
          settings = service.fetch("environment")
          mode = config.data.fetch("mongodbMode", "replica-set")
          settings["SHIP_MONGO_MODE"] = mode
          model["environment"]["#{prefix}MONGODB_REPLICA_SET"] = mode == "replica-set" ? "rs0" : ""
        end
        if key == "centrifugo" && %w[redis valkey].include?(config.services["cache"])
          cache = config.services.fetch("cache")
          address = config.renames.fetch(cache, cache)
          model["compose"]["environment"]["CENTRIFUGO_ENGINE_REDIS_ADDRESS"] =
            "${#{prefix}CENTRIFUGO_REDIS_ADDRESS:-redis://#{address}:6379}"
        end
        model
      end

      private

      def substitute(value, config)
        case value
        when String
          substitutions = { "SHIPSEED_" => prefix, "shiphostname" => host, "#{key}-shipseed" => resource,
                            "ship-app.test:8000" => "ship-app.test:#{config.port}", "SHIP_APP_HOST" => config.app,
                            "SHIP_APP_PORT" => config.port.to_s }
          value.gsub(Regexp.union(substitutions.keys)) { |token| substitutions.fetch(token) }
        when Hash
          value.to_h { |key, entry| [substitute(key, config), substitute(entry, config)] }
        when Array
          value.map { |entry| substitute(entry, config) }
        else
          value
        end
      end
    end

    attr_reader :instances, :catalog, :extensions

    def initialize(config)
      @extensions = Extensions.new(config)
      @catalog = CATALOG.merge(extensions.services)
      @primary_database = config.services["database"]
      @instances = config.services.map { |group, key| instance(config, group, key) }
      @instances += config.instances.map do |entry|
        instance(config, entry.fetch("group"), entry.fetch("service"), entry.fetch("name"))
      end
      names = instances.filter_map(&:name)
      raise Error, "Named service instances must have unique names and environment prefixes." if names.uniq != names

      defaults = instances.map(&:resource) + config.processes.keys + ["app"]
      unknown = config.renames.keys - defaults
      raise Error, "serviceNames refers to unknown services #{unknown.join(', ')}." unless unknown.empty?

      hosts = instances.map(&:host) + config.processes.keys.map { |key| config.renames.fetch(key, key) } + [config.app]
      raise Error, "Choose unique Compose names for the app, services, and processes." unless hosts.uniq == hosts && defaults.uniq == defaults
    end

    def database(name = nil)
      candidates = instances.select { |entry| entry.group == "database" && entry.name == name }
      candidates.find { |entry| entry.resource == @primary_database } || candidates.first
    end

    private

    def instance(config, group, key, name = nil)
      definition = catalog[key]
      legacy_clickhouse = group == "analytics" && key == "clickhouse"
      raise Error, "Unknown provider #{key.inspect} for #{group}." unless definition && (definition["group"] == group || legacy_clickhouse)
      raise Error, "#{definition['label']} does not support named instances." if name && !definition["named"]

      resource = name ? "#{key}-#{name}" : key
      Instance.new(key: key, name: name, host: config.renames.fetch(resource, resource), definition: definition)
    end
  end
end
