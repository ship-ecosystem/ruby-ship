require "socket"

module Ship
  module SetupOptions
    private

    def optional_service_steps
      prompts = []
      unless @options[:config].key?("mongodbMode")
        prompts << ["MongoDB mode", [%w[replica-set Replica-set], %w[standalone Standalone]],
          -> { data.fetch("mongodbMode", "replica-set") }, ->(value) { data["mongodbMode"] = value },
          nil, -> { service_selected?("mongodb") }]
      end
      unless @options[:config].key?("siloImage")
        choices = [["standard", "Standard (x86-64-v2 on x86)"], ["distroless", "Distroless (without a shell)"]]
        prompts << ["Silo image", choices, -> { data.fetch("siloImage", "standard") },
          ->(value) { data["siloImage"] = value }, nil, -> { service_selected?("silo") }]
      end
      prompts
    end

    def frontend_steps
      prompts = []
      unless @options[:config].key?("nodeAssets")
        prompts << ["Build Node.js assets?", yes_no, -> { data.fetch("nodeAssets", false) },
          ->(value) { data["nodeAssets"] = value }, nil, -> { @application.file?("package.json") }]
      end
      unless @options[:config].key?("node")
        prompts << ["Container Node.js major version", nil, -> { data.fetch("node", "24") },
          ->(value) { data["node"] = value }, ->(value) { /\A[1-9][0-9]*\z/.match?(value) }, method(:node_selected?)]
      end
      unless @options[:config].key?("packageManager")
        prompts << ["Frontend package manager", %w[npm pnpm yarn bun].map { |name| [name, name] },
          -> { data["packageManager"] || detected_package_manager }, ->(value) {
            if value != (data["packageManager"] || detected_package_manager)
              data.delete("packageManagerVersion") unless @options[:config].key?("packageManagerVersion")
            end
            data["packageManager"] = value
          }, nil, method(:node_selected?)]
      end
      unless @options[:config].key?("packageManagerVersion")
        prompts << ["Exact package-manager version (optional)", nil, -> { preview_project.package_manager_version },
          ->(value) { set_optional(data, "packageManagerVersion", value) },
          ->(value) { value.empty? || /\A(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\z/.match?(value) },
          method(:node_selected?)]
      end
      if RUBY_PLATFORM.include?("linux") && !@options[:config].key?("hostUser")
        prompts << ["Match the host user for development?", yes_no, -> { data.fetch("hostUser", true) },
          ->(value) { data["hostUser"] = value }]
      end
      prompts
    end

    def service_selected?(service)
      data.fetch("services", {}).value?(service) || data.fetch("additionalServices", []).any? { |entry| entry["service"] == service }
    end

    def node_selected? = data["nodeAssets"] || service_selected?("node")

    def detected_package_manager = preview_project.package_manager

    def yes_no = [[false, "No"], [true, "Yes"]]

    def set_optional(target, key, value)
      value.empty? ? target.delete(key) : target[key] = value
    end

    def process_options
      options = [[:done, "Continue"], [:add, "Add a custom process"]]
      @workers.each_key do |name|
        options << [name, "Enable #{name}"] unless data["processes"].key?(name) || service_resources.include?(name)
      end
      options.concat(data["processes"].keys.map { |name| [name, "Manage #{name}"] })
    end

    def manage_processes(choice)
      return if choice == :done

      if choice == :add
        edit_process
      elsif data["processes"].key?(choice)
        action = @terminal.question("Process #{choice}", [[:keep, "Keep"], [:edit, "Edit"], [:remove, "Remove"]], :keep, back: true)
        case action
        when :edit then edit_process(choice)
        when :remove then data["processes"].delete(choice)
        end
      else
        data["processes"][choice] = @workers.fetch(choice)
      end
      :stay
    end

    def edit_process(original_name = nil)
      original = data["processes"][original_name]
      definition = original.is_a?(Hash) ? original : { "command" => original }
      command = display_command(definition["command"])
      draft = { "name" => original_name, "command" => command, "healthcheck" => definition["healthcheck"] }
      http = definition["http"]&.dup || {}
      receives_http = !http.empty?
      prompts = [
        ["Process name", nil, -> { draft["name"] }, ->(value) { draft["name"] = value },
          ->(value) { available_process_name?(value, original_name) }],
        ["Process shell command", nil, -> { draft["command"] }, ->(value) { draft["command"] = value }, method(:valid_command_text?)],
        ["Does the process receive HTTP or WebSocket traffic?", yes_no, -> { receives_http }, ->(value) { receives_http = value }],
        ["Process container port", nil, -> { http["port"] }, ->(value) { http["port"] = value.to_i },
          ->(value) { valid_port_text?(value) }, -> { receives_http }],
        ["Process HTTP role", nil, -> { http.fetch("role", "websocket") }, ->(value) { http["role"] = value },
          ->(value) { !value.empty? }, -> { receives_http }],
        ["Process healthy path (optional)", nil, -> { http["health"] }, ->(value) { set_optional(http, "health", value) },
          ->(value) { value.empty? || value.start_with?("/") }, -> { receives_http }],
        ["Process public URL setting name (optional)", nil, -> { http["urlSetting"] },
          ->(value) { set_optional(http, "urlSetting", value) },
          ->(value) { value.empty? || Config::ENV_NAME.match?(value) }, -> { receives_http }],
        ["Process healthcheck command (optional)", nil, -> { draft["healthcheck"] },
          ->(value) { set_optional(draft, "healthcheck", value) }]
      ]
      return if walk(prompts, back_out: true) == :back

      updated = { "command" => draft["command"] == command ? definition["command"] : draft["command"] }
      updated["http"] = http if receives_http
      updated["healthcheck"] = draft["healthcheck"] if draft["healthcheck"]
      if original_name && original_name != draft["name"]
        data["processes"].delete(original_name)
        rename_resource(original_name, draft["name"])
      end
      data["processes"][draft["name"]] = updated.size == 1 && !original.is_a?(Hash) ? updated.fetch("command") : updated
    end

    def available_process_name?(name, original)
      return false unless Config::NAME.match?(name)

      taken = service_resources - [original]
      aliases = data.fetch("serviceNames", {}).values_at(*taken)
      !taken.include?(name) && !aliases.include?(name)
    end

    def rename_resource(from, to)
      names = data.fetch("serviceNames", {})
      names[to] = names.delete(from) if names.key?(from)
      data.fetch("portPublishing", {}).each_value do |ports|
        ports.map! { |port| port.start_with?("#{from}:") ? "#{to}:#{port.split(':', 2).last}" : port }
      end
    end

    def display_command(command) = command.is_a?(Array) ? Shellwords.join(command) : command.to_s

    def valid_command_text?(value) = !value.empty? && !value.include?("\0")

    def deploy_options
      [[:done, "Continue"], [:add, "Add a deploy command"], *data.fetch("deployCommands", []).each_with_index.map do |command, index|
        [index, "#{index + 1}. #{display_command(command)}"]
      end]
    end

    def manage_deploy_commands(choice)
      return if choice == :done

      commands = (data["deployCommands"] ||= [])
      if choice == :add
        value = @terminal.question("Deploy shell command", nil, "", back: true, validate: method(:valid_command_text?))
        commands << value unless value == :back
      else
        action = @terminal.question("Deploy command #{choice + 1}", [[:keep, "Keep"], [:edit, "Edit"], [:remove, "Remove"]], :keep, back: true)
        case action
        when :edit
          original = display_command(commands[choice])
          value = @terminal.question("Deploy shell command", nil, original, back: true, validate: method(:valid_command_text?))
          commands[choice] = value unless value == :back || value == original
        when :remove then commands.delete_at(choice)
        end
      end
      :stay
    end

    def service_name_options
      [[:done, "Continue"], *service_resources.map do |key|
        [key, "Rename #{key} (#{data.fetch('serviceNames', {}).fetch(key, key)})"]
      end]
    end

    def manage_service_names(choice)
      return if choice == :done

      names = (data["serviceNames"] ||= {})
      current = names.fetch(choice, choice)
      in_use = (service_resources - [choice]).map { |key| names.fetch(key, key) }
      value = @terminal.question("Compose service name for #{choice}", nil, current, back: true,
        validate: ->(name) { Config::NAME.match?(name) && !in_use.include?(name) })
      unless value == :back
        value == choice ? names.delete(choice) : names[choice] = value
        data.fetch("portPublishing", {}).each_value do |ports|
          ports.map! { |port| port.start_with?("#{current}:") ? "#{choice}:#{port.split(':', 2).last}" : port }
        end
      end
      :stay
    end

    def preview_project
      preview = data.merge("serviceNames" => data.fetch("serviceNames", {}).slice(*service_resources),
        "portPublishing" => { "development" => [], "production" => [] })
      if preview.dig("services", "database") == "clickhouse" && preview.dig("services", "analytics") == "clickhouse"
        preview["services"] = preview.fetch("services").reject { |group, _| group == "analytics" }
      end
      Project.new(Config.new(@root, preview))
    end

    def publication_defaults(environment, available)
      saved = data.dig("portPublishing", environment)
      return available.select { |_, endpoint| endpoint[:legacy] }.keys unless saved

      old_names = @prior.fetch("serviceNames", {}).invert
      new_names = data.fetch("serviceNames", {}).invert
      saved.filter_map do |id|
        service, target = id.split(":", 2)
        canonical = "#{new_names[service] || old_names[service] || service}:#{target}"
        id = canonical unless available.key?(id)
        id if available.key?(id)
      end.uniq
    end

    def configure_published_ports(environment, back:)
      project = preview_project
      compose = environment == "development" ? project.development : project.production
      available = compose.available_ports
      return if available.empty?

      selected = publication_defaults(environment, available)
      initial = selected.dup
      saved = EnvironmentFiles.new(project).current(compose.env_file).merge(@host_ports.fetch(environment, {}))
      labels = available.map { |id, endpoint| [id, endpoint.fetch(:label)] }
      loop do
        label = environment == "production" ? "Publish production ports (can be public)" : "Publish development ports (localhost)"
        selected = @terminal.question(label, labels, selected, back: back, multiple: true)
        return :back if selected == :back

        ports = selected_host_ports(environment, selected, available, saved, initial)
        next if ports == :back

        @host_ports[environment] = ports
        (data["portPublishing"] ||= {})[environment] = selected
        return
      end
    end

    def selected_host_ports(environment, selected, available, saved, previous)
      result = {}
      index = 0
      while index < selected.length
        id = selected.fetch(index)
        endpoint = available.fetch(id)
        variable = endpoint.fetch(:variable)
        original = saved[variable]
        suggestion = result.fetch(variable, original)
        default = valid_port_text?(suggestion, allow_zero: true) ? suggestion.to_i : preferred_host_port(endpoint)
        available_port = lambda do |value|
          next false unless valid_port_text?(value, allow_zero: true)

          port = value.to_i
          next true if port.zero?

          conflict = selected.take(index).any? do |prior_id|
            previous_endpoint = available.fetch(prior_id)
            previous_endpoint[:protocol] == endpoint[:protocol] && result[previous_endpoint[:variable]].to_i == port
          end
          !conflict && (environment == "production" || (previous.include?(id) && original.to_i == port) || local_port_available?(port, endpoint[:protocol]))
        end
        default += 1 while default < 65535 && !available_port.call(default.to_s)
        default = 0 unless available_port.call(default.to_s)
        answer = @terminal.question("#{environment.capitalize} host port for #{id} (0 for automatic)", nil, default,
          back: true, validate: available_port)
        if answer == :back
          return :back if index.zero?

          index -= 1
        else
          result[variable] = answer.to_i.to_s
          index += 1
        end
      end
      result
    end

    def preferred_host_port(endpoint) = endpoint[:fallback].positive? ? endpoint[:fallback] : endpoint.fetch(:target)

    def valid_port_text?(value, allow_zero: false)
      value.is_a?(String) && /\A(?:0|[1-9][0-9]{0,4})\z/.match?(value) && (allow_zero ? 0 : 1) <= value.to_i && value.to_i <= 65535
    end

    def local_port_available?(port, protocol)
      case protocol
      when "tcp"
        TCPServer.open("127.0.0.1", port).close
      when "udp"
        UDPSocket.open { |socket| socket.bind("127.0.0.1", port) }
      end
      true
    rescue Errno::EADDRINUSE, Errno::EACCES
      false
    rescue Errno::EPERM
      true
    end

    def finalize_publications
      flags = @options.fetch(:publish, {})
      return if flags.empty? && !data.key?("portPublishing")
      return if flags.empty? && data["portPublishing"].keys.sort == %w[development production]

      project = preview_project
      [project.development, project.production].each do |compose|
        environment = compose.production ? "production" : "development"
        (data["portPublishing"] ||= {})[environment] = flags.fetch(environment) do
          publication_defaults(environment, compose.available_ports)
        end
      end
    end
  end
end
