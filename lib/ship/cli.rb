module Ship
  class CLI
    def run(args)
      puts(args == ["--version"] || args == ["-V"] ? Ship::VERSION : "Ruby Ship #{Ship::VERSION}")
      0
    end
  end
end
