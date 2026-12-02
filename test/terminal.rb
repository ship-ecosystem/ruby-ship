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
    %w[framework server Database].each do |label|
      see.call(label)
      writer.write("\r")
    end
    screen = see.call("Analytics")
    raise "The guide was not placed at the bottom of the terminal." unless screen.match?(/\e\[24;1H +/) && screen.include?("Ctrl+U Back")

    writer.write("\e[B")
    see.call("Analytics")
    writer.write("\r")
    see.call("Cache")
    writer.write("\x15")
    screen = see.call("Analytics")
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
    screen = see.call("External network (optional)")
    raise "Expected a blank network field." if screen.include?("None")
    writer.write("\r")
    summary = see.call("Next steps")
    raise "Expected a styled summary." unless summary.include?("\e[")
    _, status = Process.wait2(pid)
    raise "Interactive setup failed (#{status.exitstatus})." unless status.success?
  end

  config = JSON.parse(File.read(File.join(root, "ship.json")))
  raise "Rails was not detected." unless config["framework"] == "rails"
  raise "Analytics selection was not saved." unless config.dig("services", "analytics") == "clickhouse"
  raise "Empty network was saved." if config.key?("externalNetwork")
end

puts "Ruby Ship terminal navigation, styling, and setup passed."
