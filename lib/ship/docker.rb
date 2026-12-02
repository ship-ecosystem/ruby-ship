require "open3"
require "shellwords"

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

    def run(*argv)
      process = Process.spawn(*argv, chdir: project.root)
      _, status = Process.wait2(process)
      status.exitstatus || 128 + status.termsig
    rescue Errno::ENOENT => error
      raise Error, "Cannot run #{argv.first}. #{error.message}"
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
      files = @files || project.compose_files(production)
      file = @env_file || (production ? project.production.env_file : project.development.env_file)
      ["docker", "compose", "--project-directory", project.root, "--env-file", file,
       *files.flat_map { |path| ["-f", path] }]
    end
  end
end
