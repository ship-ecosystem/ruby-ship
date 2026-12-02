require "io/console"

module Ship
  class Terminal
    class Cancelled < Error; end
    COLORS = { title: 96, key: 36, value: 97, muted: 90, ok: 32, warning: 33, error: 31, heading: 35 }.freeze

    attr_reader :input, :output, :error

    def initialize(input: $stdin, output: $stdout, error: $stderr)
      @input, @output, @error = input, output, error
    end

    def interactive? = input.tty? && output.tty? && ENV["TERM"] != "dumb"
    def color? = !ENV.key?("NO_COLOR") && ENV["TERM"] != "dumb" && (output.tty? || ENV["FORCE_COLOR"] == "1")

    def paint(value, style)
      color? ? "\e[#{COLORS.fetch(style)}m#{value}\e[0m" : value.to_s
    end

    def title(text)
      output.puts(paint(text, :title))
    end

    def status(text, kind = :ok)
      indicator = { ok: "✓", warning: "!", error: "×", muted: "·" }.fetch(kind)
      output.puts("#{paint(indicator, kind)} #{text}")
    end

    def table(rows)
      return if rows.empty?

      key_width = [rows.map { |label, *_| label.length }.max, 42].min
      rows.each do |label, value, style|
        output.puts("  #{paint(label.ljust(key_width), :key)}  #{paint(value, style || :value)}")
      end
    end

    def grid(headings, rows)
      widths = headings.each_index.map { |index| ([headings[index].length] + rows.map { |row| row[index].first.length }).max }
      if output.tty?
        _, columns = output.winsize
        available = columns - 2 * headings.length
        while columns.positive? && widths.sum > available
          index = widths.each_index.max_by { |i| widths[i] - headings[i].length }
          break if widths[index] <= headings[index].length

          widths[index] -= 1
        end
      end
      [headings.map { |heading| [heading, :heading] }, *rows].each do |row|
        columns = row.each_with_index.map do |(value, _), index|
          value.chars.each_slice(widths[index]).map(&:join)
        end
        columns.map(&:length).max.times do |line|
          cells = row.each_index.map do |index|
            value = columns[index].fetch(line, "")
            paint(index == widths.length - 1 ? value : value.ljust(widths[index]), row[index].last)
          end
          output.puts("  #{cells.join('  ').rstrip}")
        end
      end
    end

    def section(text)
      output.puts
      output.puts(paint(text, :heading))
    end

    def build_progress(message, log)
      unless interactive? && color? && !ENV.key?("CI")
        output.puts(message)
        output.flush
        return yield nil
      end

      frames = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏".chars.cycle
      clear = "\r\e[2K"
      update = lambda do
        _, columns = output.winsize
        width = columns.positive? ? [columns - 1, 1].max : 79
        title = "#{frames.next} #{message}".byteslice(0, width).scrub
        detail = "  #{recent_build_activity(log)}".byteslice(0, width).scrub
        output.print(clear, paint(title, :title), "\n", clear, paint(detail, :muted), "\e[1A")
        output.flush
      end
      update.call
      yield update
    ensure
      if update
        output.print("\n", clear, "\e[1A", clear)
        output.puts(message)
        output.flush
      end
    end

    def screen
      output.print("\e[?1049h\e[?25l")
      output.flush
      input.raw { yield }
    ensure
      output.print("\e[?25h\e[?1049l")
      output.flush
    end

    def question(prompt, options, default, back:, validate: nil, multiple: false)
      options ? select(prompt, options, default, back, multiple) : edit(prompt, default.to_s, back, validate)
    end

    private

    def recent_build_activity(log)
      size = log.size
      length = [8192, size].min
      return "" if length.zero?

      tail = log.pread(length, size - length).force_encoding(Encoding::UTF_8).scrub
      tail.gsub(/\e(?:\][^\a\e]*(?:\a|\e\\)|\[[0-?]*[ -\/]*[@-~])/, "")
          .split(/[\r\n]/).reverse_each do |line|
        activity = line.gsub(/[[:cntrl:]]/, " ").strip
        return activity unless activity.empty?
      end
      ""
    end

    def select(prompt, options, default, back, multiple)
      selected = Array(default).dup if multiple
      index = options.index { |value, _| value == (multiple ? selected.first : default) } || 0
      hint = multiple ? "↑/↓ Move  ·  Space Toggle  ·  Enter Confirm" : "↑/↓ Select  ·  Enter Confirm"
      loop do
        height, = input.winsize
        size = [[height - 8, 2].max, options.length].min
        offset = (index / size) * size
        rows = options.slice(offset, size).each_with_index.map do |(value, label), position|
          label = "#{selected.include?(value) ? '☑' : '☐'} #{label}" if multiple
          if position + offset == index
            "#{paint('›', :ok)} #{paint(label, :title)}"
          else
            "  #{label}"
          end
        end
        render(prompt, rows, hint, back)
        case key
        when :up then index = (index - 1) % options.length
        when :down then index = (index + 1) % options.length
        when " "
          if multiple
            value = options[index].first
            selected.include?(value) ? selected.delete(value) : selected.push(value)
          end
        when :enter
          return multiple ? options.map(&:first).intersection(selected) : options[index].first
        when :back then return :back if back
        when :cancel then raise Cancelled, "Setup cancelled."
        end
      end
    end

    def edit(prompt, value, back, validate)
      message = nil
      loop do
        render(prompt, ["#{paint('›', :ok)} #{value}#{paint('▏', :title)}", message].compact, "Enter Confirm", back)
        case (choice = key)
        when :enter
          return value.strip if !validate || validate.call(value.strip)

          message = paint("Enter a valid value.", :warning)
        when :back then return :back if back
        when :cancel then raise Cancelled, "Setup cancelled."
        when :erase then value = value[0...-1]
        when String then value += choice if choice.match?(/\A[[:print:]]\z/)
        end
      end
    end

    def render(prompt, rows, hint, back)
      height, width = input.winsize
      width = 80 if width < 1
      height = 24 if height < 1
      guide = [hint, ("Ctrl+U Back" if back), "Ctrl+C Cancel"].compact.join("  ·  ")
      margin = [(width - guide.length) / 2, 0].max
      output.print("\e[H\e[2J", "  ", paint("Ruby Ship", :title), "\r\n\r\n  ", prompt, "\r\n\r\n",
        rows.map { |line| "  #{line}" }.join("\r\n"), "\e[#{height};1H", " " * margin, paint(guide, :muted))
      output.flush
    end

    def key
      character = input.getch
      case character
      when "\r", "\n" then :enter
      when "\x15" then :back
      when "\x03", "\x04", nil then :cancel
      when "\x7f", "\x08" then :erase
      when "\e"
        return unless IO.select([input], nil, nil, 0.1)

        prefix = input.getch
        return unless ["[", "O"].include?(prefix) && IO.select([input], nil, nil, 0.1)

        { "A" => :up, "B" => :down }[input.getch]
      else character
      end
    end
  end
end
