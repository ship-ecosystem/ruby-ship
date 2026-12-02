require "digest"
require "time"
require "tmpdir"

module Ship
  class Release
    TAG = /\A[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}\z/
    PLATFORM = /\A[a-z0-9]+\/[a-z0-9_]+(?:\/[A-Za-z0-9._-]+)?\z/
    ID = /\Asha256:[0-9a-f]{64}\z/
    ENV_NAMES = /^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=/

    def initialize(project, terminal)
      @project, @terminal = project, terminal
    end

    def run(command, args)
      options = {}
      OptionParser.new do |cli|
        cli.on("--tag TAG", String) { |tag| options[:tag] = tag }
        cli.on("--platform PLATFORM", String) { |platform| options[:platform] = platform }
        cli.on("--no-cache") { options[:no_cache] = true }
        cli.on("--verbose") { options[:verbose] = true }
        if command == "release"
          cli.on("--no-env") { options[:no_env] = true }
          cli.on("--force") { options[:force] = true }
        end
      end.parse!(args)
      tag = options[:tag] || args.shift || (command == "build" ? "local" : nil)
      raise Error, "Provide a valid Docker image tag using ship #{command} --tag TAG." unless args.empty? && tag && TAG.match?(tag)
      if options[:platform] && !PLATFORM.match?(options[:platform])
        raise Error, "Platform must use OS/ARCH or OS/ARCH/VARIANT."
      end

      source = source_metadata
      @project.regenerate
      config = @project.config
      if command == "release" && !config.data.key?("name")
        raise Error, "Set a stable application name with ship init --name NAME before releasing."
      end

      @terminal.title(command == "release" ? "Releasing #{config.name} · #{tag}" : "Building #{config.name} · #{tag}")
      if command == "build"
        with_build_stack(tag, options) do |docker, model|
          build(docker, model, options)
          @terminal.status("Production images built.")
          @terminal.table(image_owners(model).map { |ref, name| [name, ref] })
        end
      else
        export(tag, source, options)
      end
      0
    end

    private

    def with_build_stack(tag, options)
      editable = Marshal.load(Marshal.dump(@project.production.model))
      image = "#{@project.config.name}-ruby-ship"
      editable.fetch("services").each do |name, service|
        if service["image"] == "#{image}:production"
          service["image"] = "#{image}:#{tag}"
        elsif service["build"]
          service["image"] = "#{@project.config.name}-#{name}:#{tag}"
        end
        service["platform"] = options[:platform] if options[:platform]
      end
      Dir.mktmpdir("ruby-ship-build-") do |work|
        file = File.join(work, "compose.yml")
        Project.atomic_write(file, YAML.dump(editable), 0o600)
        env = @project.path(@project.production.env_file)
        files = [file, *@project.compose_files(true).drop(1)]
        docker = Docker.new(@project, production: true, files: files, env_file: env)
        model = editable
        if files.length > 1
          model = JSON.parse(docker.checked_compose("config", "--format", "json", "--no-interpolate", "--no-env-resolution", "--no-path-resolution"))
        end
        if options[:no_env]
          defaults = required_settings(YAML.dump(model)).map { |name| "#{name}=ship_runtime_only" }.join("\n")
          build_env = File.join(work, "build.env")
          Project.atomic_write(build_env, "#{File.read(env)}\n#{defaults}\n", 0o600)
          docker = Docker.new(@project, production: true, files: files, env_file: build_env)
        end

        yield docker, model
      end
    end

    def build(docker, model, options)
      secrets = model.fetch("secrets", {}).filter_map do |name, source|
        file = source["file"]
        name if file && !File.file?(File.expand_path(file, @project.root))
      end
      raise Error, "Add the missing build secret files for #{secrets.join(', ')} under .ship-secrets/." unless secrets.empty?

      owners = image_owners(model).values
      raise Error, "No project-owned images were found." if owners.empty?

      flags = ["--pull"]
      flags << "--no-cache" if options[:no_cache]
      flags.unshift("--progress", "plain") if options[:verbose]
      if options[:verbose]
        result = docker.compose("--progress", "plain", "build", *flags.drop(2), *owners)
      else
        result = docker.compose("build", *flags, *owners)
      end
      raise Error, "The Docker image build failed." unless result.zero?
    end

    def export(tag, source, options)
      parent = @project.path("dist/ship")
      FileUtils.mkdir_p(parent)
      destination = File.join(parent, tag)
      File.open(File.join(parent, ".#{tag}.lock"), File::RDWR | File::CREAT, 0o600) do |lock|
        raise Error, "Release #{tag} is already building." unless lock.flock(File::LOCK_EX | File::LOCK_NB)
        raise Error, "Release #{tag} already exists. Use a new tag or --force." if File.exist?(destination) && !options[:force]

        with_build_stack(tag, options) do |docker, model|
          validate_portability(model)
          validate_environment(model) unless options[:no_env]
          build(docker, model, options)
          owners = image_owners(model)
          groups = model.fetch("services").group_by { |_, service| service.fetch("image") }
          pull = groups.reject { |ref, _| owners.key?(ref) }.values.map { |users| users.first.first }
          if !pull.empty? && !docker.compose("pull", *pull).zero?
            raise Error, "Pulling the release's infrastructure images failed."
          end
          stage = Dir.mktmpdir(".release-", parent)
          begin
            manifest = package(docker, stage, tag, model, groups, owners, source, options)
            if File.exist?(destination)
              replace(stage, destination, parent)
            else
              File.rename(stage, destination)
            end
            @terminal.status("Release created.")
            @terminal.table([["Directory", destination], ["Platform", manifest.fetch("platform")],
                             ["Built images", manifest.fetch("images").length.to_s],
                             ["Registry images", manifest.fetch("pulledImages").length.to_s]])
            @terminal.status("This release contains production settings in .env.", :warning) unless options[:no_env]
          ensure
            FileUtils.remove_entry(stage) if File.exist?(stage)
          end
        end
      end
    end

    def replace(stage, destination, parent)
      backup = Dir.mktmpdir(".previous-", parent)
      old = File.join(backup, "release")
      File.rename(destination, old)
      begin
        File.rename(stage, destination)
      rescue SystemCallError
        File.rename(old, destination)
        raise
      ensure
        FileUtils.remove_entry(backup) if File.exist?(destination) && File.exist?(backup)
      end
    end

    def validate_portability(model)
      unless model["name"] == @project.config.name
        raise Error, "The release's Compose project name must match ship.json."
      end
      model.fetch("services").each do |name, service|
        unless service["image"].is_a?(String) && !service["image"].empty?
          raise Error, "Service #{name} needs a release image name."
        end
        if service.fetch("volumes", []).any? { |entry| bind_mount?(entry) }
          raise Error, "Service #{name} uses a host bind mount. Use a named volume or include the files in its image."
        end
        if service.key?("secrets") || service.key?("configs")
          raise Error, "Service #{name} uses runtime configs or secrets. Supply runtime settings in .env."
        end
        if Array(service["env_file"]).any? { |entry| (entry.is_a?(Hash) ? entry["path"] : entry) != ".env.production" }
          raise Error, "Service #{name} references a separate environment file. Move its settings into .env.production."
        end
      end
    end

    def validate_environment(model)
      required = required_settings(YAML.dump(model))
      values = File.readlines(@project.path(@project.production.env_file)).each_with_object({}) do |line, env|
        if (match = ENV_NAMES.match(line))
          value = match.post_match.strip
          env[match[1]] = !value.empty? && !value.start_with?("#", %q(''), %q(""))
        end
      end
      missing = required.reject { |name| values[name] }
      return if missing.empty?

      raise Error, "Set #{missing.join(', ')} in .env.production or export the release with --no-env."
    end

    def required_settings(yaml)
      yaml.scan(Compose::ENV_VAR).filter_map { |name, operator, _, _| name if operator&.end_with?("?") }.uniq.sort
    end

    def bind_mount?(entry)
      entry.is_a?(Hash) ? entry["type"] == "bind" : entry.include?(":") && !/\A[a-zA-Z0-9_-]+:/.match?(entry)
    end

    def image_owners(model)
      model.fetch("services").each_with_object({}) do |(name, service), owners|
        owners[service.fetch("image")] ||= name if service["build"]
      end
    end

    def inspect_image(docker, ref)
      image = JSON.parse(docker.checked("docker", "image", "inspect", ref)).first
      if image && ID.match?(image["Id"].to_s) && image["Os"] && image["Architecture"]
        return image
      end

      raise Error, "Docker did not report a valid ID and platform for #{ref}."
    end

    def registry_image(ref, image)
      reference = ref.split("@", 2).first
      repository = reference.sub(/:[^:\/]+\z/, "")
      name = ->(value) { value.sub(/\A(?:docker\.io\/)?(?:library\/)?/, "") }
      digest = Array(image["RepoDigests"]).filter_map do |entry|
        repo, sha = entry.split("@", 2)
        sha if name.call(repo) == name.call(repository) && ID.match?(sha.to_s)
      end.first
      raise Error, "No registry digest found for #{ref}." unless digest

      "#{reference}@#{digest}"
    end

    def package(docker, stage, tag, model, groups, owners, source, options)
      FileUtils.mkdir_p(File.join(stage, "images"))
      services = model.fetch("services")
      model.delete("secrets")
      images, pulled, platforms = [], [], []
      groups.each do |ref, users|
        info = inspect_image(docker, ref)
        names = users.map(&:first).sort
        if (owner = owners[ref])
          platforms << [info["Os"], info["Architecture"], info["Variant"]].reject { |part| part.to_s.empty? }.join("/")
          archive = "images/#{owner}.tar"
          target = File.join(stage, archive)
          unless docker.run("docker", "save", "-o", target, ref).zero?
            raise Error, "Docker could not archive #{ref}."
          end
          images << { "ref" => ref, "id" => info.fetch("Id"), "file" => archive,
                      "sha256" => Digest::SHA256.file(target).hexdigest, "services" => names }
        else
          pinned = registry_image(ref, info)
          names.each { |name| services.fetch(name)["image"] = pinned }
          pulled << { "ref" => pinned, "services" => names }
        end
      end
      raise Error, "Release images must use a single platform." unless platforms.uniq.length == 1

      services.each_value do |entry|
        entry.delete("build")
        entry["env_file"] = [{ "path" => ".env", "required" => false }] if entry.key?("env_file")
      end
      yaml = YAML.dump(model)
      manifest = manifest_for(stage, tag, model, yaml, images, pulled, platforms.first, source, options)
      Project.atomic_write(File.join(stage, "docker-compose.yml"), yaml)
      write_deploy(stage, manifest["deploy"]) if manifest["deploy"]
      write_readme(stage, manifest)
      Project.atomic_write(File.join(stage, "release.json"), JSON.pretty_generate(manifest) + "\n")
      manifest
    end

    def manifest_for(stage, tag, model, yaml, images, pulled, platform, source, options)
      env = File.read(@project.path(@project.production.env_file))
      referenced = yaml.scan(Compose::ENV_VAR)
      required = required_settings(yaml)
      keys = (env.scan(ENV_NAMES).flatten + required).uniq.sort
      Project.atomic_write(File.join(stage, ".env"), env, 0o600) unless options[:no_env]
      roles = @project.production.roles
      services = model.fetch("services").to_h do |name, entry|
        volumes = entry.fetch("volumes", []).filter_map do |volume|
          volume_name = volume.is_a?(Hash) ? volume["source"] : volume.split(":", 2).first
          volume_name if model.fetch("volumes", {}).key?(volume_name)
        end.uniq.sort
        health = entry["healthcheck"]
        [name, { "role" => roles.fetch(name, "infrastructure"), "image" => entry["image"],
                 "healthcheck" => !health.nil? && !health["disable"] && Array(health["test"]).first != "NONE", "volumes" => volumes }]
      end
      needs = services.filter_map { |name, entry| name if entry["role"] == "infrastructure" }.sort
      app = @project.config.app
      commands = @project.config.deploy
      deploy = commands.empty? ? nil : { "service" => app, "needs" => needs, "commands" => commands }
      networks = model.fetch("networks", {}).filter_map { |key, value| value.fetch("name", key) if value && value["external"] }.uniq.sort
      {
        "format" => "ship-release", "app" => model.fetch("name"), "tag" => tag, "createdAt" => Time.now.utc.iso8601,
        "builder" => { "package" => "ruby-ship", "version" => Ship::VERSION },
        "source" => source, "platform" => platform, "compose" => "docker-compose.yml",
        "images" => images, "pulledImages" => pulled, "http" => @project.production.http, "services" => services,
        "framework" => @project.app.framework, "runtime" => @project.config.server,
        "env" => { "file" => options[:no_env] ? nil : ".env", "keys" => keys,
                   "required" => required, "referenced" => referenced.map { |name, _, _, shorthand| name || shorthand }.uniq.sort },
        "deploy" => deploy, "requires" => { "networks" => networks },
        "console" => { "service" => app, "user" => "ship", "shell" => ["sh"], "commands" => @project.app.console }
      }.tap { |manifest| manifest["extensions"] = @project.services.extensions.metadata if @project.services.extensions.metadata }
    end

    def write_deploy(stage, deploy)
      lines = ["#!/bin/sh", "set -eu", 'cd "$(dirname "$0")"']
      needs = deploy.fetch("needs")
      lines << Shellwords.join(["docker", "compose", "up", "-d", "--wait", *needs]) unless needs.empty?
      deploy.fetch("commands").each do |command|
        lines << Shellwords.join(["docker", "compose", "run", "--rm", "--no-deps", "-T", deploy.fetch("service"), *command])
      end
      Project.atomic_write(File.join(stage, "deploy-commands.sh"), lines.join("\n") + "\n", 0o755)
    end

    def write_readme(stage, manifest)
      instructions = manifest.fetch("images").map { |image| "docker load -i #{image.fetch('file')}" }
      pulled = manifest.fetch("pulledImages").flat_map { |image| image.fetch("services") }
      instructions << Shellwords.join(["docker", "compose", "pull", *pulled]) unless pulled.empty?
      instructions << "./deploy-commands.sh" if manifest["deploy"]
      instructions << "docker compose up -d --wait"
      env = manifest.dig("env", "file") ? "Keep the bundled .env private." : "Provide production settings in .env."
      text = "# Release #{manifest.fetch('tag')}\n\n#{manifest.fetch('app')} · #{manifest.fetch('platform')}\n\n#{env}\n\n" \
             "Create any external networks in release.json before deployment. Run these commands from this directory.\n\n" \
             "```sh\n#{instructions.join("\n")}\n```\n"
      Project.atomic_write(File.join(stage, "README.md"), text)
    end

    def source_metadata
      docker = Docker.new(@project)
      commit, _, valid = docker.capture("git", "rev-parse", "HEAD")
      return { "gitCommit" => nil, "dirty" => nil } unless valid && /\A[0-9a-f]{40,64}\z/.match?(commit.strip)

      exclude = %w[dist/ship docker-compose.generated.yml docker-compose.production.generated.yml docker/ship]
      status, _, ok = docker.capture("git", "status", "--porcelain", "--", ".", *exclude.map { |file| ":(exclude)#{file}" })
      { "gitCommit" => commit.strip, "dirty" => ok ? !status.strip.empty? : nil }
    end
  end
end
