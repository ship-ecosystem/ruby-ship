require "rubygems"
require_relative "config"

module Ship
  class Application
    RUBY_PATCHES = { "3.3" => "3.3.14", "3.4" => "3.4.13", "4.0" => "4.0.10" }.freeze
    FRAMEWORKS = { "rails" => "Ruby on Rails", "hanami" => "Hanami", "sinatra" => "Sinatra",
                   "roda" => "Roda", "rack" => "Generic Rack" }.freeze
    SERVERS = { "puma" => "Puma", "thruster" => "Puma with Thruster", "falcon" => "Falcon" }.freeze
    ENTRYPOINT = ["ruby", "/usr/local/bin/ship-entrypoint"].freeze
    RAILS_DATABASE_GEMS = { "postgres" => "pg", "mysql" => "mysql2", "mariadb" => "mysql2",
                            "sqlserver" => "activerecord-sqlserver-adapter" }.freeze

    attr_reader :config, :lockfile, :gems, :bundler, :ruby

    def initialize(config)
      @config = config
      @lockfile = read("Gemfile.lock")
      @gems = lockfile.scan(/^ {4}([a-zA-Z0-9_-]+) \([^)\n]+\)\r?$/).flatten.uniq
      @bundler = lockfile[/^BUNDLED WITH\r?\n\s+(\d+\.\d+\.\d+)\r?$/, 1]
      declared = read(".ruby-version").strip.delete_prefix("ruby-")
      locked = lockfile[/^RUBY VERSION\r?\n\s+ruby (\d+\.\d+\.\d+)(?:p-?\d+)?/, 1]
      requested = declared.empty? ? locked || "3.4" : declared
      branch = requested[/\A\d+\.\d+/]
      @ruby = RUBY_PATCHES[branch]
      @ruby = requested if @ruby && /\A\d+\.\d+\.\d+\z/.match?(requested)
    end

    def framework
      config.framework || detect_framework
    end

    def detect_framework
      return "rails" if file?("bin/rails") && file?("config/application.rb")
      return "hanami" if file?("config/app.rb") && gem?("hanami")
      %w[sinatra roda].find { |name| gem?(name) } || "rack"
    end

    def gem?(name) = gems.include?(name)
    def sqlite? = config.services["database"] == "sqlite"
    def anycable_available? = framework == "rails" && (gem?("anycable-rails") || gem?("anycable-rails-core"))
    def assets? = framework == "rails" && (gem?("propshaft") || gem?("sprockets-rails"))
    def node? = config.data.fetch("nodeAssets", file?("package.json") && (gem?("jsbundling-rails") || gem?("cssbundling-rails") || gem?("vite_rails")))
    def health_path
      return unless framework == "rails"

      route = read("config/routes.rb")[/^\s*get\s+["'](\/?[a-zA-Z0-9_\/-]+)["']\s*(?:,\s*to:|=>)\s*["']rails\/health#show["']/, 1]
      "/#{route.delete_prefix('/')}" if route
    end
    def env_name = framework == "rails" ? "RAILS_ENV" : framework == "hanami" ? "HANAMI_ENV" : "RACK_ENV"

    def missing_database_gem(provider)
      return unless framework == "rails" && gem?("activerecord") && file?("config/database.yml")

      adapter = RAILS_DATABASE_GEMS[provider]
      adapter if adapter && !gem?(adapter)
    end

    def exec_command(command)
      framework == "rails" ? [*ENTRYPOINT, *command] : command
    end

    def problems
      issues = []
      issues << "Gemfile is missing. Run Ship in the Ruby application directory." unless file?("Gemfile")
      issues << "Gemfile.lock must record a stable BUNDLED WITH version. Run bundle lock first." unless bundler
      issues << "Use a supported MRI Ruby branch: #{RUBY_PATCHES.keys.join(', ')}." unless ruby
      issues << "Unknown framework #{framework}." unless FRAMEWORKS.key?(framework)
      issues << "Unknown server #{config.server}." unless SERVERS.key?(config.server)
      issues << "Set up a config.ru Rack entry point." unless file?("config.ru")
      issues << "The Rails adapter requires bin/rails and config/application.rb." if framework == "rails" && !(file?("bin/rails") && file?("config/application.rb"))
      %w[hanami sinatra roda].each do |name|
        issues << "Check that the #{name} gem is in Gemfile.lock." if framework == name && !gem?(name)
      end
      needed = config.server == "falcon" ? ["falcon"] : ["puma"]
      needed << "thruster" if config.server == "thruster"
      needed.each { |name| issues << "Add #{name} to the application bundle and update Gemfile.lock." unless gem?(name) }
      issues << "Thruster is a Rails production server profile." if config.server == "thruster" && framework != "rails"
      issues
    end

    def command(production)
      port = config.port.to_s
      return ["bundle", "exec", "falcon", "serve", "--bind", "http://0.0.0.0:#{port}"] if config.server == "falcon"

      puma = ["bundle", "exec", "puma", "-b", "tcp://0.0.0.0:#{port}", "config.ru"]
      if production && config.server == "thruster"
        return ["bundle", "exec", "thrust", "bundle", "exec", "puma", "-b", "tcp://127.0.0.1:#{thruster_target}", "config.ru"]
      end
      return ["bundle", "exec", "ruby", "bin/rails", "server", "-b", "0.0.0.0", "-p", port] if !production && framework == "rails"
      if !production && framework == "hanami"
        flags = file?("Guardfile") && gem?("hanami-reloader") ? [] : ["--no-code-reloading"]
        return ["bundle", "exec", "hanami", "server", "--host", "0.0.0.0", "--port", port, *flags]
      end

      puma
    end

    def thruster_target = config.port == 3001 ? 3002 : 3001

    def console
      commands = { "bundle" => ["bundle"], "ruby" => ["bundle", "exec", "ruby"],
                   "rake" => ["bundle", "exec", "rake"] }
      commands["rails"] = ["bundle", "exec", "ruby", "bin/rails"] if framework == "rails"
      commands["hanami"] = ["bundle", "exec", "hanami"] if framework == "hanami"
      commands
    end

    def workers
      choices = {}
      choices["solid-queue"] = ["bundle", "exec", "ruby", "bin/jobs", "start"] if gem?("solid_queue") && file?("bin/jobs")
      choices["sidekiq"] = ["bundle", "exec", "sidekiq"] if gem?("sidekiq")
      choices["good-job"] = ["bundle", "exec", "good_job", "start"] if gem?("good_job")
      choices
    end

    def file?(path) = File.file?(File.join(config.root, path))

    private

    def read(path) = file?(path) ? File.read(File.join(config.root, path)) : ""
  end
end
