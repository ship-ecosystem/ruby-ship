require "pty"
require "timeout"
require "tmpdir"
require "fileutils"
require "json"
require "io/console"

executive = File.expand_path("../exe/ship", __dir__)

Dir.mktmpdir("ruby-ship-terminal-") do |root|
  FileUtils.cp_r(Dir.glob(File.join(__dir__, "fixtures/rack/*")), root)
  FileUtils.mkdir_p([File.join(root, "bin"), File.join(root, "config")])
  FileUtils.touch([File.join(root, "bin/rails"), File.join(root, "config/application.rb")])
  PTY.spawn({ "TERM" => "xterm-256color", "NO_COLOR" => nil }, RbConfig.ruby, executive, "-C", root, "init") do |reader, writer, pid|
    reader.winsize = [24, 100]
    buffer = +""
    see = lambda do |word|
      marker = "Ctrl+C Cancel"
      Timeout.timeout(5) { buffer << reader.readpartial(4096) until buffer.include?(marker) || buffer.include?("Next steps") }
      ending = buffer.index(marker) ? buffer.index(marker) + marker.length : buffer.length
      current = buffer.slice!(0, ending)
      raise "Expected screen to show #{word}." unless current.include?(word)

      current
    end
    %w[framework server].each do |label|
      see.call(label)
      writer.write("\r")
    end
    screen = see.call("Database")
    raise "The guide was not placed at the bottom of the terminal." unless screen.match?(/\e\[24;1H +/) && screen.include?("Ctrl+U Back")

    2.times do
      writer.write("\e[A")
      screen = see.call("Database")
    end
    raise "ClickHouse was not offered in the Database picker." unless screen.include?("\e[96mClickHouse")
    writer.write("\r")
    see.call("Cache")
    writer.write("\x15")
    screen = see.call("Database")
    raise "Back did not restore the selected ClickHouse option." unless screen.include?("\e[96mClickHouse")

    writer.write("\r")
    %w[Cache Message Local Object Search].each do |label|
      see.call(label)
      writer.write("\r")
    end
    screen = see.call("Real-time messaging")
    raise "Rails without an AnyCable gem must only offer compatible real-time providers." if screen.include?("AnyCable") ||
      !screen.include?("None") || !screen.include?("Centrifugo") || !screen.include?("Mercure")
    writer.write("\r")
    %w[Browser Frontend].each do |label|
      see.call(label)
      writer.write("\r")
    end
    see.call("Other named services")
    writer.write("\e[B")
    see.call("Other named services")
    writer.write("\r")
    see.call("Service category")
    writer.write("\r")
    screen = see.call("Service provider")
    raise "PostgreSQL was not offered as a named database." unless screen.include?("PostgreSQL")
    writer.write("\r")
    see.call("Instance name")
    "reporting".each_char do |character|
      writer.write(character)
      see.call("Instance name")
    end
    writer.write("\r")
    screen = see.call("Other named services")
    raise "Named service was not shown in the menu." unless screen.include?("Manage reporting (PostgreSQL)")
    writer.write("\r")
    screen = see.call("External network (optional)")
    raise "Expected a blank network field." if screen.include?("None")
    writer.write("\r")
    summary = see.call("Next steps")
    raise "Expected a styled summary." unless summary.include?("\e[")
    raise "Expected four environment tables with styled key statuses." unless
      %w[.env .env.example .env.production .env.production.example].all? { |file| summary.include?("\e[96m#{file}\e[0m") } &&
      summary.include?("\e[32mAdded")
    _, status = Process.wait2(pid)
    raise "Interactive setup failed (#{status.exitstatus})." unless status.success?
  end

  config = JSON.parse(File.read(File.join(root, "ship.json")))
  raise "Rails was not detected." unless config["framework"] == "rails"
  raise "ClickHouse was not saved as the database." unless config.dig("services", "database") == "clickhouse" && !config["services"].key?("analytics")
  raise "The extra named database was not saved." unless config["additionalServices"] == [
    { "group" => "database", "service" => "postgres", "name" => "reporting" }
  ]
  raise "Empty network was saved." if config.key?("externalNetwork")
end

puts "Ruby Ship terminal navigation, styling, and setup passed."
