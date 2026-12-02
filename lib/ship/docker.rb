require "json"
require "open3"
require "tempfile"

module Ship
  class Docker
    attr_reader :project, :production

    def initialize(project, production: false, files: nil, env_file: nil)
      @project, @production = project, production
      @files, @env_file = files, env_file
    end

    def compose(*args)
      run(*compose_command, *args)
    end

    def read_compose(*args)
      capture(*compose_command, *args)
    end

    def run(*argv, **redirects)
      process = Process.spawn(*argv, chdir: project.root, **redirects)
      if block_given?
        until (finished = Process.wait2(process, Process::WNOHANG))
          yield
          sleep(0.08)
        end
        _, status = finished
      else
        _, status = Process.wait2(process)
      end
      status.exitstatus || 128 + status.termsig
    rescue Errno::ENOENT => error
      raise Error, "Cannot run #{argv.first}. #{error.message}"
    end

    def build(*args, terminal:, message:, verbose: false)
      argv = [*compose_command, "--progress", "plain", "build", *args]
      if verbose
        terminal.output.puts(message)
        terminal.output.flush
        return run(*argv, in: File::NULL)
      end

      Tempfile.create(["ruby-ship-build", ".log"], binmode: true) do |log|
        status = terminal.build_progress(message, log) do |update|
          run(*argv, in: File::NULL, out: log, err: [:child, :out], &update)
        end
        unless status.zero?
          log.rewind
          IO.copy_stream(log, terminal.error)
          terminal.error.flush
        end
        status
      end
    end

    def with_development_images(*targets, terminal:, verbose: false, rebuild: true)
      model = development_model(targets)
      services = model.fetch("services").select { |_, definition| definition["build"] }
      requested = services.keys
      unless rebuild
        requested = services.filter_map do |name, definition|
          image = definition["image"] || "#{model.fetch('name')}-#{name}"
          platform = definition["platform"] || ENV["DOCKER_DEFAULT_PLATFORM"]
          flags = platform.to_s.empty? ? [] : ["--platform", platform]
          _, _, present = capture("docker", "image", "inspect", *flags, image)
          name if !present || %w[always build].include?(definition["pull_policy"])
        end
      end
      if requested.any?
        message = targets.length == 1 ? "Building development images for #{targets.first}…" : "Building development images for #{project.config.name}…"
        status = build(*requested, terminal: terminal, message: message, verbose: verbose)
        return status unless status.zero?
      end
      return yield self if services.empty?

      # Use local tags for built services while letting registry-only services be pulled.
      policies = services.transform_values { { "pull_policy" => "never" } }
      Tempfile.create(["ruby-ship-images", ".json"]) do |file|
        file.write(JSON.generate("services" => policies))
        file.flush
        yield Docker.new(project, files: [*compose_files, file.path], env_file: @env_file)
      end
    end

    def capture(*argv)
      stdout, stderr, status = Open3.capture3(*argv, chdir: project.root)
      [stdout, stderr, status.success?]
    rescue Errno::ENOENT => error
      ["", "Cannot run #{argv.first}. #{error.message}", false]
    end

    def checked(*argv)
      output, error, ok = capture(*argv)
      raise Error, error.strip.empty? ? "#{argv.first} failed." : error.strip unless ok

      output
    end

    def checked_compose(*args) = checked(*compose_command, *args)

    def compose_command
      file = @env_file || (production ? project.production.env_file : project.development.env_file)
      ["docker", "compose", "--project-directory", project.root, "--env-file", file,
       *compose_files.flat_map { |path| ["-f", path] }]
    end

    private

    def compose_files = @files || project.compose_files(production)

    def development_model(targets)
      model = JSON.parse(checked_compose("config", "--no-env-resolution", "--format", "json", *targets))
      return model if model.is_a?(Hash) && model["name"].is_a?(String) && model["services"].is_a?(Hash)

      raise Error, "Docker Compose did not return a valid development service model."
    rescue JSON::ParserError
      raise Error, "Docker Compose did not return a valid development service model."
    end
  end
end
