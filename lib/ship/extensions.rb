require "digest"

module Ship
  class Extensions
    attr_reader :services, :definitions

    def initialize(config)
      @services = {}
      @definitions = []
      config.data.fetch("extensions", []).each do |relative|
        source = read_extension(config.root, relative)
        extension = Module.new.module_eval(source, File.join(config.root, relative), 1)
        unless extension.is_a?(Hash) && extension.keys == ["services"] && extension["services"].is_a?(Hash)
          raise Error, "Extension #{relative} must return a hash with a services entry."
        end

        extension["services"].each do |key, definition|
          unless key.is_a?(String) && Config::NAME.match?(key) && valid_service?(definition)
            raise Error, "Extension #{relative} has an invalid service definition for #{key.inspect}."
          end
          if Services::CATALOG.key?(key) || services.key?(key)
            raise Error, "Extension #{relative} redefines the service #{key}."
          end
          services[key] = definition
        end
        definitions << [relative, Digest::SHA256.hexdigest(source)]
      rescue SyntaxError, StandardError => error
        raise if error.is_a?(Error)

        raise Error, "Could not load extension #{relative}. #{error.class}: #{error.message}"
      end
    end

    def metadata
      return unless definitions.any?

      { "definitions" => definitions.map(&:first).sort, "fingerprint" => Digest::SHA256.hexdigest(JSON.generate(definitions.sort)) }
    end

    private

    def read_extension(root, relative)
      path = File.realpath(File.expand_path(relative, root))
      unless path.start_with?(File.realpath(root) + File::SEPARATOR) && File.file?(path)
        raise Error, "Extension #{relative} must resolve to a Ruby file in the project."
      end
      File.read(path)
    end

    def valid_service?(value)
      return false unless value.is_a?(Hash) && value["group"].is_a?(String) && Config::NAME.match?(value["group"]) &&
        value["label"].is_a?(String) && !value["label"].empty? && [true, false].include?(value["named"])

      %w[development production].any? { |mode| value.key?(mode) } &&
        %w[development production].all? { |mode| !value.key?(mode) || valid_mode?(value[mode]) }
    end

    def valid_mode?(value)
      value.is_a?(Hash) && value["compose"].is_a?(Hash) &&
        (value["compose"]["image"].is_a?(String) || value["compose"]["build"].is_a?(Hash)) &&
        value.fetch("environment", {}).is_a?(Hash) && value.fetch("environment", {}).values.all? { |item| item.is_a?(String) } &&
        value.fetch("http", []).is_a?(Array) && value.fetch("http", []).all? do |endpoint|
          endpoint.is_a?(Hash) && endpoint["port"].is_a?(Integer) && (1..65535).cover?(endpoint["port"]) &&
            endpoint["role"].is_a?(String) && !endpoint["role"].empty? &&
            (endpoint["health"].nil? || (endpoint["health"].is_a?(String) && endpoint["health"].start_with?("/"))) &&
            (endpoint["urlSetting"].nil? || (endpoint["urlSetting"].is_a?(String) && Config::ENV_NAME.match?(endpoint["urlSetting"])))
        end
    end
  end
end
