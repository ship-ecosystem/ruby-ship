require "fileutils"
require "tempfile"
require_relative "compose"

module Ship
  class Project
    GENERATED = %w[ship.json docker-compose.generated.yml docker-compose.production.generated.yml].freeze
    SOURCE = File.join(Config::ROOT, "templates")
    IGNORE = %w[/.env /.env.production /.ship-secrets/ /.ruby-ship.lock /dist/ship/].freeze
    DOCKER_IGNORE = %w[.git .env .env.* **/.env **/.env.* .ship-secrets **/.ship-secrets
                       .npmrc **/.npmrc .bundle vendor/bundle node_modules tmp log storage/*.sqlite3*
                       config/master.key config/credentials/*.key dist/ship .ruby-ship.lock].freeze
    OVERRIDES = %w[docker-compose.override.yml docker-compose.override.yaml compose.override.yml compose.override.yaml].freeze
    PRODUCTION_OVERRIDES = %w[docker-compose.production.override.yml docker-compose.production.override.yaml
                              compose.production.override.yml compose.production.override.yaml].freeze

    attr_reader :config, :app, :services, :development, :production

    def initialize(config)
      @config = config
      @app = Application.new(config)
      @services = Services.new(config)
      @development = Compose.new(app, services)
      @production = Compose.new(app, services, production: true)
    end

    def root = config.root

    def check
      problems = app.problems
      if app.node?
        lockfile = { "npm" => "package-lock.json", "pnpm" => "pnpm-lock.yaml", "yarn" => "yarn.lock", "bun" => "bun.lock" }[package_manager]
        problems << "Add #{lockfile} for the selected #{package_manager} asset build." if lockfile && !app.file?(lockfile) &&
          !(package_manager == "bun" && app.file?("bun.lockb"))
      end
      problems << "Node asset builds require package.json." if app.node? && !app.file?("package.json")
      problems << "SQLite was selected. Add sqlite3 to Gemfile and update Gemfile.lock." if app.sqlite? && !app.gem?("sqlite3")
      if (adapter = app.missing_database_gem(config.services["database"]))
        problems << "Rails needs #{adapter} for #{services.database.label}. Run bundle add #{adapter} and retry."
      end
      if config.services["broadcasting"] == "anycable" && !app.anycable_available?
        problems << "AnyCable requires a Rails application with anycable-rails or anycable-rails-core in Gemfile.lock."
      end
      problems
    end

    def regenerate(write_config: false)
      issues = check
      raise Error, issues.join("\n") unless issues.empty?

      changes = {}
      File.open(path(".ruby-ship.lock"), File::RDWR | File::CREAT, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        append_missing(".gitignore", IGNORE, changes)
        append_missing(".dockerignore", DOCKER_IGNORE, changes)
        update("ship.json", JSON.pretty_generate(config.data) + "\n", changes) if write_config
        update("docker/ship/Dockerfile", dockerfile, changes)
        build_ignore = [File.read(path(".dockerignore")).chomp, "", "# Protected build context exclusions", *DOCKER_IGNORE, ""].join("\n")
        update("docker/ship/Dockerfile.dockerignore", build_ignore, changes)
        update("docker/ship/entrypoint.rb", File.read(File.join(SOURCE, "entrypoint.rb")), changes)
        if config.services["frontend"] == "node"
          update("docker/ship/node/Dockerfile", node_dockerfile, changes)
          update("docker/ship/node/Dockerfile.dockerignore", build_ignore, changes)
        end
        services.instances.map(&:key).uniq.intersection(%w[garage mongodb]).each do |key|
          Dir.children(File.join(SOURCE, key)).sort.each do |file|
            update("docker/ship/#{key}/#{file}", File.binread(File.join(SOURCE, key, file)), changes)
          end
        end
        [development, production].each do |compose|
          update(compose.filename, compose.yaml, changes)
          update_env(compose.env_file, compose.settings, changes, example: false)
          update_env("#{compose.env_file}.example", compose.settings, changes, example: true)
        end
      end
      changes
    end

    def compose_files(production_mode)
      compose = production_mode ? production : development
      overrides = production_mode ? PRODUCTION_OVERRIDES : OVERRIDES
      [compose.filename, overrides.find { |file| app.file?(file) }].compact
    end

    def path(relative) = File.join(root, relative)

    def self.atomic_write(path, content, permissions = 0o644)
      FileUtils.mkdir_p(File.dirname(path))
      Tempfile.create([".ship-", ".tmp"], File.dirname(path), binmode: true) do |file|
        file.chmod(permissions)
        file.write(content)
        file.flush
        file.close
        File.rename(file.path, path)
      end
    end

    private

    def node_dockerfile
      <<~DOCKER
        FROM node:#{config.data.fetch('node', '24')}-bookworm-slim
        ARG SHIP_UID=1000
        ARG SHIP_GID=1000
        RUN usermod --uid 2001 node && groupmod --gid 2001 node \\
            && (getent group "$SHIP_GID" >/dev/null || groupadd --gid "$SHIP_GID" ship) \\
            && useradd --no-log-init --non-unique --uid "$SHIP_UID" --gid "$SHIP_GID" --create-home ship \\
            && mkdir -p /app/node_modules && chown -R "$SHIP_UID:$SHIP_GID" /app
        #{install_package_manager}WORKDIR /app
        USER ship
      DOCKER
    end

    def update(relative, contents, changes, permissions = 0o644)
      file = path(relative)
      existed = File.exist?(file)
      return if existed && File.binread(file) == contents

      self.class.atomic_write(file, contents, existed ? File.stat(file).mode & 0o777 : permissions)
      changes[relative] = existed ? "Updated" : "Created"
    end

    def append_missing(relative, entries, changes)
      old = File.file?(path(relative)) ? File.read(path(relative)) : ""
      missing = entries - old.lines.map(&:strip)
      return if missing.empty?

      update(relative, [old.rstrip, "# Ruby Ship", *missing, ""].reject.with_index { |line, index| index.zero? && line.empty? }.join("\n"), changes)
    end

    def update_env(relative, settings, changes, example:)
      old = File.file?(path(relative)) ? File.read(path(relative)) : ""
      known = old.scan(/^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=/).flatten
      missing = settings.keys.sort - known
      return if missing.empty? && File.file?(path(relative))

      lines = missing.map do |key|
        setting = settings.fetch(key)
        value = setting["required"] ? "" : setting["value"]
        value = "" if value.include?("${") || value.include?("\n")
        value = "'#{value.gsub("'", "\\\\'")}'" unless value.empty?
        "#{key}=#{value}"
      end
      addition = ["# Ruby Ship settings", *lines, ""].join("\n")
      contents = old.empty? ? addition : "#{old.chomp}\n\n#{addition}"
      update(relative, contents, changes, example ? 0o644 : 0o600)
    end

    def package_manager
      config.data["packageManager"] || declared_manager&.[](1) || %w[pnpm yarn bun].find do |name|
        { "pnpm" => %w[pnpm-lock.yaml], "yarn" => %w[yarn.lock], "bun" => %w[bun.lock bun.lockb] }.fetch(name).any? { |file| app.file?(file) }
      end || "npm"
    end

    def declared_manager
      return @declared_manager if defined?(@declared_manager)
      return unless app.file?("package.json") && (app.node? || config.services["frontend"] == "node")

      @declared_manager = /\A(npm|pnpm|yarn|bun)@(\d+\.\d+\.\d+)(?:\+[^\s]+)?\z/.match(asset_manifest["packageManager"].to_s)
    end

    def asset_manifest
      @asset_manifest ||= JSON.parse(File.read(path("package.json"))).tap do |data|
        raise Error, "package.json must contain an object." unless data.is_a?(Hash)
      end
    rescue JSON::ParserError
      raise Error, "package.json contains invalid JSON."
    end

    def package_manager_version
      configured = config.data["packageManagerVersion"]
      configured || (declared_manager[2] if declared_manager&.[](1) == package_manager)
    end

    def install_package_manager
      version = package_manager_version
      tool = package_manager
      if tool == "yarn" && version && !version.start_with?("1.")
        return "RUN npm install --global corepack && rm -f /usr/local/bin/yarn /usr/local/bin/yarnpkg && corepack enable && corepack install --global yarn@#{version}\n"
      end
      version ||= { "yarn" => "1.22.22", "pnpm" => "10" }[tool]
      return "" if tool == "npm" && version.nil?

      flags = tool == "yarn" ? " --force" : ""
      "RUN npm install --global#{flags} #{tool}#{version ? "@#{version}" : ''}\n"
    end

    def dockerfile
      node = app.node?
      manager = package_manager
      version = package_manager_version
      install = {
        "npm" => "npm ci", "pnpm" => "pnpm install --frozen-lockfile",
        "yarn" => version&.start_with?("1.") ? "yarn install --frozen-lockfile" : "yarn install --immutable",
        "bun" => "bun install --frozen-lockfile"
      }.fetch(manager)
      install = "yarn install --frozen-lockfile" if manager == "yarn" && !version
      public_names = config.data.fetch("build", {}).fetch("publicEnv", {}).keys
      secret_names = config.data.fetch("build", {}).fetch("secrets", [])
      mounts = secret_names.map { |name| "--mount=type=secret,id=#{name},env=#{name},required=true" }
      bundle_run = "RUN #{mounts.join(' ')}".rstrip
      npm_install = install
      if config.data.dig("build", "npmrc")
        npm_install = "NPM_CONFIG_USERCONFIG=/run/secrets/ship_npmrc #{install}"
        mounts << "--mount=type=secret,id=ship_npmrc,required=true"
      end
      run = "RUN #{mounts.join(' ')}".rstrip
      asset_steps = []
      if node
        asset_steps << "#{run} #{npm_install}"
        if !app.assets? && !app.gem?("vite_rails")
          scripts = asset_manifest["scripts"]
          asset_steps << "#{run} #{manager} run build" if scripts.is_a?(Hash) && scripts.key?("build")
        end
      end
      asset_steps << "#{run} SECRET_KEY_BASE_DUMMY=1 bundle exec rails assets:precompile" if app.assets?
      asset_steps << "#{run} bundle exec vite build" if app.gem?("vite_rails") && !app.assets? && node
      architecture = "ruby:#{app.ruby}-slim-bookworm"
      prefix = node ? "FROM node:#{config.data.fetch('node', '24')}-bookworm-slim AS ship-node\n" : ""
      node_copy = node ? "COPY --from=ship-node /usr/local/ /usr/local/\n#{install_package_manager}" : ""
      node_cleanup = node ? "RUN rm -rf /app/node_modules\n" : ""
      sqlite = app.sqlite? ? " sqlite3" : ""
      <<~DOCKER
        # syntax=docker/dockerfile:1.14
        #{prefix}FROM #{architecture} AS base
        RUN apt-get update && apt-get upgrade -y \\
            && apt-get install --no-install-recommends -y build-essential pkg-config git curl \\
               libpq-dev default-libmysqlclient-dev libsqlite3-dev libyaml-dev freetds-dev#{sqlite} \\
            && rm -rf /var/lib/apt/lists/*
        WORKDIR /app
        ENV BUNDLE_FROZEN=true
        RUN gem install --no-document bundler -v #{app.bundler}
        COPY docker/ship/entrypoint.rb /usr/local/bin/ship-entrypoint
        ENTRYPOINT #{JSON.generate(Application::ENTRYPOINT)}

        FROM base AS development
        ARG SHIP_UID=1000
        ARG SHIP_GID=1000
        RUN if ! getent group "$SHIP_GID" >/dev/null; then groupadd --gid "$SHIP_GID" ship; fi \\
            && useradd --no-log-init --non-unique --uid "$SHIP_UID" --gid "$SHIP_GID" --create-home ship \\
            && mkdir -p /app/storage /app/node_modules \\
            && chown -R "$SHIP_UID:$SHIP_GID" /app /usr/local/bundle
        #{node_copy}COPY --chown=ship Gemfile Gemfile.lock ./
        COPY --chown=ship . .
        USER ship
        #{bundle_run} bundle install
        ENV BUNDLE_FROZEN=false

        FROM base AS production-build
        #{node_copy}ENV BUNDLE_WITHOUT=development:test #{app.env_name}=production
        COPY Gemfile Gemfile.lock ./
        COPY . .
        #{bundle_run} bundle install && rm -rf /usr/local/bundle/cache
        #{public_names.map { |name| "ARG #{name}" }.join("\n")}
        #{asset_steps.join("\n")}
        #{node_cleanup}

        FROM #{architecture} AS production
        RUN apt-get update && apt-get upgrade -y \\
            && apt-get install --no-install-recommends -y curl libpq5 libmariadb3 libsqlite3-0 libyaml-0-2 libsybdb5#{sqlite} \\
            && rm -rf /var/lib/apt/lists/* \\
            && groupadd --gid 10001 ship && useradd --uid 10001 --gid ship --create-home ship
        WORKDIR /app
        ENV BUNDLE_FROZEN=true BUNDLE_WITHOUT=development:test #{app.env_name}=production
        COPY --from=production-build /usr/local/bundle /usr/local/bundle
        COPY --from=production-build /usr/local/bin/ship-entrypoint /usr/local/bin/ship-entrypoint
        COPY --chown=ship:ship --from=production-build /app /app
        RUN mkdir -p /app/tmp /app/log /app/storage && chown ship:ship /app/tmp /app/log /app/storage
        USER ship
        ENTRYPOINT #{JSON.generate(Application::ENTRYPOINT)}
      DOCKER
    end
  end
end
