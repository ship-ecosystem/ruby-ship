require "json"
require "shellwords"

module Ship
  class Error < StandardError; end

  class Config
    ROOT = File.expand_path("../..", __dir__)
    SCHEMA = "https://raw.githubusercontent.com/ship-ecosystem/spec/main/schemas/ship.schema.json"
    NAME = /\A[a-z][a-z0-9]*(?:[-_][a-z0-9]+)*\z/
    INSTANCE_NAME = /\A[a-z][a-z0-9_]*\z/
    NETWORK = /\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/
    PORT = /\A[A-Za-z0-9][A-Za-z0-9_.-]*:([1-9][0-9]{0,4})(?:\/(?:udp|sctp))?\z/
    ENV_NAME = /\A[A-Za-z_][A-Za-z0-9_]*\z/
    KEYS = %w[$schema name framework server port services additionalServices serviceNames
              externalNetwork publishPorts portPublishing extensions siloImage hostUser deployCommands
              processes mongodbMode node nodeAssets build packageManager packageManagerVersion].freeze

    attr_reader :data, :root

    def self.read(root, required: true)
      path = File.join(root, "ship.json")
      return {} if !required && !File.exist?(path)

      value = JSON.parse(File.read(path))
      raise Error, "ship.json must contain an object." unless value.is_a?(Hash)

      value
    rescue Errno::ENOENT
      raise Error, "ship.json is missing. Run ship init in the application directory."
    rescue JSON::ParserError
      raise Error, "ship.json contains invalid JSON."
    end

    def self.name_for(root)
      name = File.basename(root).downcase.gsub(/[^a-z0-9]+/, "-").sub(/\A[^a-z]+/, "").sub(/-\z/, "")
      name.empty? ? "ruby-app" : name
    end

    def self.argv(command)
      command.is_a?(String) ? ["sh", "-lc", command] : command
    end

    def initialize(root, data)
      @root, @data = root, data
      validate!
    end

    def name = data.fetch("name", self.class.name_for(root))
    def app = renames.fetch("app", "app")
    def renames = data.fetch("serviceNames", {})
    def services = data.fetch("services", {})
    def instances = data.fetch("additionalServices", [])
    def networks = Array(data["externalNetwork"])
    def processes = data.fetch("processes", {})
    def deploy = data.fetch("deployCommands", []).map { |command| Config.argv(command) }
    def port = data.fetch("port", 3000)
    def framework = data["framework"]
    def server = data.fetch("server", "puma")

    private

    def validate!
      problems = []
      unknown = data.keys - KEYS
      problems << "Unsupported Ruby Ship settings: #{unknown.join(', ')}." unless unknown.empty?
      problems << "name must be a lowercase Compose project name." unless name.is_a?(String) && NAME.match?(name)
      %w[framework server].each do |key|
        problems << "#{key} must be a valid key." if data.key?(key) && !(data[key].is_a?(String) && NAME.match?(data[key]))
      end
      problems << "port must be an integer from 1 to 65535." unless valid_port?(port)
      validate_string_map("services", services, problems)
      validate_string_map("serviceNames", renames, problems)
      valid_instances = instances.is_a?(Array) && instances.all? do |entry|
        entry.is_a?(Hash) && entry.keys.sort == %w[group name service] &&
          %w[group service].all? { |key| entry[key].is_a?(String) && NAME.match?(entry[key]) } &&
          entry["name"].is_a?(String) && INSTANCE_NAME.match?(entry["name"])
      end
      problems << "additionalServices must contain valid group, service and name entries." unless valid_instances
      if data.key?("externalNetwork") && (!networks.any? || networks.uniq != networks ||
          !networks.all? { |value| value.is_a?(String) && NETWORK.match?(value) })
        problems << "externalNetwork must be a network name or a nonempty list of unique network names."
      end
      %w[hostUser nodeAssets publishPorts].each do |key|
        problems << "#{key} must be a boolean." if data.key?(key) && ![true, false].include?(data[key])
      end
      if data.key?("portPublishing")
        definition = data["portPublishing"]
        valid = definition.is_a?(Hash) && definition.keys.sort == %w[development production] &&
          definition.values.all? do |ports|
            ports.is_a?(Array) && ports.uniq == ports && ports.all? do |value|
              match = PORT.match(value) if value.is_a?(String)
              match && valid_port?(match[1].to_i)
            end
          end
        problems << "portPublishing requires both development and production lists of SERVICE:PORT mappings." unless valid
      end
      if !processes.is_a?(Hash) || !processes.all? { |key, value| NAME.match?(key) && valid_process?(value) }
        problems << "processes must contain valid names and commands, with optional healthcheck and HTTP settings."
      end
      commands = data.fetch("deployCommands", [])
      problems << "deployCommands must contain commands." unless commands.is_a?(Array) && commands.all? { |command| valid_command?(command) }
      extensions = data.fetch("extensions", [])
      problems << "extensions must list unique Ruby files." unless extensions.is_a?(Array) && extensions.uniq == extensions &&
        extensions.all? { |entry| entry.is_a?(String) && entry.end_with?(".rb") && !entry.empty? }
      problems << "mongodbMode must be standalone or replica-set." if data.key?("mongodbMode") && !%w[standalone replica-set].include?(data["mongodbMode"])
      problems << "siloImage must be standard or distroless." if data.key?("siloImage") && !%w[standard distroless].include?(data["siloImage"])
      problems << "node must be a Node.js major version." if data.key?("node") && !(data["node"].is_a?(String) && /\A[1-9][0-9]*\z/.match?(data["node"]))
      if data.key?("packageManager") && !%w[npm pnpm yarn bun].include?(data["packageManager"])
        problems << "packageManager must be npm, pnpm, yarn, or bun."
      end
      if data.key?("packageManagerVersion") && !(data["packageManagerVersion"].is_a?(String) &&
          /\A(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\z/.match?(data["packageManagerVersion"]))
        problems << "packageManagerVersion must be a pinned version."
      end
      problems << "build must contain valid publicEnv, secrets, and npmrc settings." if data.key?("build") && !valid_build?(data["build"])
      problems << "$schema must be a string." if data.key?("$schema") && !data["$schema"].is_a?(String)
      raise Error, problems.join("\n") unless problems.empty?
    end

    def validate_string_map(key, value, problems)
      unless value.is_a?(Hash) && value.all? { |name, entry| NAME.match?(name) && entry.is_a?(String) && NAME.match?(entry) }
        problems << "#{key} must map valid names to valid names."
      end
    end

    def valid_port?(value) = value.is_a?(Integer) && (1..65535).cover?(value)

    def valid_build?(build)
      return false unless build.is_a?(Hash) && (build.keys - %w[publicEnv secrets npmrc]).empty?

      public_env = build.fetch("publicEnv", {})
      secrets = build.fetch("secrets", [])
      public_env.is_a?(Hash) && public_env.all? { |key, value| ENV_NAME.match?(key) && value.is_a?(String) && !value.include?("\0") } &&
        secrets.is_a?(Array) && secrets.uniq == secrets && secrets.all? do |key|
          key.is_a?(String) && ENV_NAME.match?(key) && key != "ship_npmrc" &&
            !/\A(?:VITE_|NEXT_PUBLIC_|NUXT_PUBLIC_|PUBLIC_|GATSBY_|REACT_APP_)/.match?(key)
        end && [true, false].include?(build.fetch("npmrc", false))
    end

    def valid_command?(command)
      elements = command.is_a?(Array) ? command : [command]
      elements.first.is_a?(String) && !elements.first.strip.empty? &&
        elements.all? { |value| value.is_a?(String) && !value.include?("\0") }
    end

    def valid_process?(value)
      return valid_command?(value) unless value.is_a?(Hash)
      return false unless (value.keys - %w[command healthcheck http]).empty? && valid_command?(value["command"])
      return false if value.key?("healthcheck") && !(value["healthcheck"].is_a?(String) && valid_command?(value["healthcheck"]))
      return true unless value.key?("http")

      http = value["http"]
      http.is_a?(Hash) && (http.keys - %w[port role health urlSetting]).empty? && valid_port?(http["port"]) &&
        http["role"].is_a?(String) && !http["role"].empty? &&
        (http["health"].nil? || (http["health"].is_a?(String) && http["health"].start_with?("/"))) &&
        (http["urlSetting"].nil? || (http["urlSetting"].is_a?(String) && ENV_NAME.match?(http["urlSetting"])))
    end
  end
end
