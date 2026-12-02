module Ship
  class EnvironmentFiles
    FILES = {
      ".env" => "Development settings",
      ".env.example" => "Development template",
      ".env.production" => "Production settings",
      ".env.production.example" => "Production template"
    }.freeze
    ASSIGNMENT = /^(?<prefix>[\uFEFF \t]*(?:export[ \t]+)?(?<key>[A-Za-z_][A-Za-z0-9_]*)[ \t]*=)(?<space>[ \t]*?)(?<value>"(?:\\.|[^"\\])*"|'(?:\\'|[^'])*'|[^\r\n]*?)(?<tail>[ \t]+#[^\r\n]*|[ \t]*)(?=\r?$)/
    SENSITIVE = /(?:^|_)(?:key|password|passwd|pwd|secret|token|credentials?|auth|dsn|pin)(?:_|$)/i
    URL_CREDENTIALS = %r{://[^/?#\s]+@|[?&](?:token|secret|password|api[_-]?key)=}i
    DEV_TOOL = /(?:^|_)(?:SELENIUM_REMOTE_URL|PLAYWRIGHT_WS_URL|PW_TEST_CONNECT_WS_ENDPOINT|PLAYWRIGHT_BASE_URL|CYPRESS_BASE_URL|CYPRESS_INSTALL_BINARY|VITE_PORT|MAILPIT_WEB_PORT)\z/
    GROUPS = {
      "Application" => %w[APP_ PORT RAILS_ RACK_ HANAMI_ SHIP_],
      "Database" => %w[DB_ DATABASE_ MONGODB_ CLICKHOUSE_],
      "Cache" => %w[REDIS_ VALKEY_ MEMCACHED_],
      "Storage" => %w[AWS_ GARAGE_ RUSTFS_ SEAWEEDFS_ SILO_],
      "Search" => %w[MEILISEARCH_ ELASTICSEARCH_ TYPESENSE_],
      "Mail" => %w[MAIL_ MAILPIT_],
      "Messaging" => %w[RABBITMQ_ AMQP_ CENTRIFUGO_ MERCURE_ ANYCABLE_],
      "Development tools" => %w[VITE_ SELENIUM_ PLAYWRIGHT_ PW_TEST_ CYPRESS_]
    }.freeze

    def initialize(project)
      @project = project
      @named_services = project.services.instances.select(&:name).sort_by { |entry| -entry.name.length }
    end

    def write(changes, host_ports: {})
      development = definitions(@project.development).merge(port_definitions(host_ports["development"]))
      production = definitions(@project.production).merge(port_definitions(host_ports["production"]))
      old_development = previous_definitions(@project.development)
      old_production = previous_definitions(@project.production)
      update_local_app_url(development, old_development, host_ports.dig("development", "APP_PORT"))

      reports = {}
      reports[".env"] = reconcile(".env", development, old_development, changes, seed: read(".env.example"))
      custom = placeholders(values(read(".env")).keys - development.keys)
      reports[".env.example"] = reconcile(".env.example", custom.merge(safe_defaults(development)),
        old_development, changes)
      prod_defaults = custom.reject { |key, _| DEV_TOOL.match?(key) }.merge(safe_defaults(production))
      reports[".env.production"] = reconcile(".env.production", prod_defaults, old_production, changes, production: true)
      custom_production = values(read(".env.production")).keys - (old_production.keys | production.keys)
      reports[".env.production.example"] = reconcile(".env.production.example",
        placeholders(custom_production).merge(prod_defaults), old_production, changes, production: true)
      reports
    end

    def current(name) = values(read(name))

    private

    def port_definitions(ports)
      (ports || {}).transform_values { |port| { value: port, fixed: true } }
    end

    def update_local_app_url(development, previous, host_port)
      default = development.dig("APP_URL", :value)
      return unless host_port && host_port != "0" && default&.start_with?("http://localhost:")

      saved = current(File.file?(@project.path(".env")) ? ".env" : ".env.example")
      local_urls = [default, previous.dig("APP_URL", :value), "http://localhost:#{saved['APP_PORT']}"]
      return unless saved["APP_URL"].to_s.empty? || local_urls.include?(saved["APP_URL"])

      development["APP_URL"] = { value: "http://localhost:#{host_port}", fixed: true }
    end

    def read(name)
      path = @project.path(name)
      File.file?(path) ? File.read(path) : ""
    end

    def definitions(compose, model = compose.model)
      settings = compose.settings(model).transform_values do |entry|
        value = entry.fetch("value")
        value = "" if value.include?('$') || value.match?(/[[:cntrl:]]/)
        { value: value, required: entry.fetch("required") }
      end
      if model.equal?(compose.model)
        compose.http.filter_map { |endpoint| endpoint["urlSetting"] }.each do |key|
          settings[key] ||= { value: "", required: false }
        end
      end
      app = model.fetch("services", {})[@project.config.app]
      app&.fetch("environment", {})&.each do |key, value|
        next unless Config::ENV_NAME.match?(key) && value.is_a?(String) && !value.empty? && !value.match?(/[\$[:cntrl:]]/)
        next if sensitive?(key, value) || !key.match?(/(?:\A(?:RAILS_ENV|RACK_ENV|HANAMI_ENV|PORT|SHIP_DATABASE|SHIP_SQLITE_PATH)\z|_(?:HOST|PORT|URL|ENDPOINT|PROTOCOL)\z)/)

        settings[key] = { value: value, fixed: key != "APP_URL" }
      end
      settings
    end

    def previous_definitions(compose)
      model = YAML.safe_load(read(compose.filename), aliases: true)
      return {} unless model.is_a?(Hash) && model["services"].is_a?(Hash)

      definitions(compose, model)
    rescue Psych::Exception
      {}
    end

    def placeholders(keys) = keys.to_h { |key| [key, { value: "" }] }

    def safe_defaults(settings)
      settings.to_h do |key, entry|
        [key, entry.merge(value: entry[:required] || sensitive?(key, entry.fetch(:value)) ? "" : entry.fetch(:value))]
      end
    end

    def assignments(text)
      matches = []
      text.scan(ASSIGNMENT) { matches << Regexp.last_match }
      matches.group_by { |entry| entry["key"] }
    end

    def decode(raw)
      if raw.start_with?("'") && raw.end_with?("'")
        raw[1...-1].gsub("\\'") { "'" }
      elsif raw.start_with?('"') && raw.end_with?('"')
        escapes = { 'n' => "\n", 'r' => "\r", 't' => "\t" }
        raw[1...-1].gsub(/\\([nrt"\\$])/) { escapes.fetch(Regexp.last_match(1), Regexp.last_match(1)) }
      else
        raw.strip
      end
    end

    def values(text) = assignments(text).transform_values { |entries| decode(entries.last["value"]) }

    def quote(value)
      value.empty? ? "" : JSON.generate(value)
    end

    def reconcile(name, desired, previous, changes, seed: "", production: false)
      path = @project.path(name)
      exists = File.file?(path)
      original = exists ? File.read(path) : ""
      current = exists ? original : seed
      example = name.end_with?(".example")
      entries = assignments(current)
      outdated = entries.keys.select do |key|
        next false if desired.key?(key)
        next true if production && DEV_TOOL.match?(key)

        old = previous[key]
        value = decode(entries[key].last["value"])
        old && entries[key].length == 1 && (value == old[:value] || (example && value.empty?)) &&
          (example || value.empty? || !sensitive?(key, value))
      end
      replacements = desired.keys & entries.keys
      replacements.select! do |key|
        value = decode(entries[key].last["value"])
        definition = desired.fetch(key)
        old = previous[key]
        managed_default = old && value == old[:value] && (!sensitive?(key, value) || example)
        definition.fetch(:value) != value && (definition[:fixed] || managed_default)
      end
      content = current.gsub(ASSIGNMENT) do |line|
        assignment = Regexp.last_match
        key = assignment["key"]
        if outdated.include?(key)
          assignment["tail"].strip
        elsif replacements.include?(key) && entries[key].last.begin(0) == assignment.begin(0)
          assignment["prefix"] + assignment["space"] + quote(desired[key][:value]) + assignment["tail"]
        else
          line
        end
      end
      missing = desired.keys - entries.keys
      unless missing.empty?
        eol = current.include?("\r\n") ? "\r\n" : "\n"
        content += eol if !content.empty? && !content.end_with?("\n")
        content += eol unless content.empty?
        content += ["# Ruby Ship settings", *missing.sort.map { |key| "#{key}=#{quote(desired.fetch(key).fetch(:value))}" }, ""].join(eol)
      end
      if !exists || content != original
        destination = exists ? File.realpath(path) : path
        mode = exists ? File.stat(destination).mode & 0o777 : (example ? 0o644 : 0o600)
        Project.atomic_write(destination, content, mode)
        changes[name] = exists ? "Updated" : "Created"
      end
      rows(values(original), values(content), desired)
    end

    def rows(before, after, desired)
      (after.keys | before.keys).sort.map do |key|
        value = after[key]
        status = if !after.key?(key) then "Removed"
        elsif !before.key?(key) then "Added"
        elsif before[key] != value then "Updated"
        else "Unchanged"
        end
        definition = desired[key]
        shown = if value.to_s.empty?
          "—"
        elsif definition && !sensitive?(key, value) && public_value?(key, value, definition)
          value
        else
          "******"
        end
        purpose = definition&.fetch(:required, false) ? "#{source(key)} · Required" : source(key)
        [key, shown, purpose, status]
      end
    end

    def sensitive?(key, value) = SENSITIVE.match?(key) || URL_CREDENTIALS.match?(value)

    def public_value?(key, value, definition)
      return true if (definition.key?(:required) || definition.key?(:fixed)) &&
        (key.end_with?("_PORT") || key.include?("_HOST_PORT_")) && /\A\d{1,5}\z/.match?(value)
      return true if key == "APP_URL" && definition[:value] == value &&
        %r{\Ahttps?://(?:localhost|127\.0\.0\.1|ship-app\.test)(?::\d{1,5})?\z}.match?(value)

      definition[:value] == value && definition[:fixed] && source(key) != "Project setting"
    end

    def source(key)
      instance = @named_services.find { |entry| key.start_with?(entry.prefix) }
      return "#{instance.label} (#{instance.name})" if instance
      return "Published host port" if key == "APP_PORT"
      return "Published host port" if key.include?("_HOST_PORT_")
      return "Browser testing" if DEV_TOOL.match?(key)

      GROUPS.find { |_, prefixes| prefixes.any? { |prefix| key.start_with?(prefix) } }&.first || "Project setting"
    end
  end
end
