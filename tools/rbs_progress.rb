#!/usr/bin/env ruby
# frozen_string_literal: true

# Reports, per component, how many public methods have an inline RBS signature.
#
#   tools/rbs_progress.rb [--files] [--missing] [component ...]
#
# "Public" follows RDoc: not private or protected, and not hidden by :nodoc:
# (the class's own methods), :nodoc: all (also what is nested), or
# :stopdoc: (until :startdoc: or the end of the enclosing class or module).
# initialize counts as public because it is the signature of new, and
# attributes count once per name, even for attr_accessor.
#
# A method is annotated if the comment block right above it has a line starting
# with "#:". An attribute is annotated by a trailing "#:" instead.

require "optparse"
require "prism"

class RBSProgress
  ROOT = File.expand_path("..", __dir__)

  Entry = Struct.new(:path, :line, :owner, :name, :singleton, :visibility, :nodoc, :annotated, keyword_init: true) do
    def counted?
      visibility == :public && !nodoc
    end

    def label
      "#{owner}#{singleton ? "." : "#"}#{name}"
    end
  end

  Frame = Struct.new(:owner, :singleton, :visibility, :nodoc, :nodoc_all, :entries, keyword_init: true)

  class FileAnalyzer
    ANNOTATION = /\A#:\s/
    NODOC      = /\A#\s*:nodoc:(?<all>\s+all\b)?/
    STOPDOC    = /\A#\s*:stopdoc:/
    STARTDOC   = /\A#\s*:startdoc:/

    VISIBILITIES       = %i[public protected private].freeze
    CLASS_VISIBILITIES = { private_class_method: :private, public_class_method: :public }.freeze
    ATTRIBUTES         = %i[attr_reader attr_writer attr_accessor].freeze
    IMPLICITLY_PRIVATE = %i[initialize_copy initialize_clone initialize_dup respond_to_missing?].freeze

    attr_reader :entries

    def initialize(path)
      @path = path
      @entries = []
      @containers = [1..Float::INFINITY]
      @comments = {}
    end

    # Returns false if the file has syntax errors.
    def analyze
      result = Prism.parse_file(@path)
      return false if result.failure?

      result.comments.each do |comment|
        @comments[comment.location.start_line] = comment if comment.is_a?(Prism::InlineComment)
      end

      visit(result.value.statements, new_frame(owner: nil, singleton: false, nodoc: false, nodoc_all: false))
      apply_stopdoc
      true
    end

    private
      def new_frame(owner:, singleton:, nodoc:, nodoc_all:)
        Frame.new(owner: owner, singleton: singleton, visibility: :public, nodoc: nodoc, nodoc_all: nodoc_all, entries: [])
      end

      def visit(node, frame)
        case node
        when Prism::ClassNode, Prism::ModuleNode
          visit_container(node, frame)
        when Prism::SingletonClassNode
          visit_singleton_class(node, frame)
        when Prism::BlockNode, Prism::LambdaNode
          visit_block(node, frame)
        when Prism::DefNode
          visit_def(node, frame)
        when Prism::CallNode
          visit_call(node, frame)
        else
          visit_children(node, frame)
        end
      end

      def visit_children(node, frame)
        node.compact_child_nodes.each { |child| visit(child, frame) }
      end

      def visit_container(node, parent)
        mode = nodoc_mode(comments_for(node))
        frame = new_frame(
          owner: [parent.owner, constant_name(node.constant_path)].compact.join("::"),
          singleton: false,
          nodoc: !mode.nil?,
          nodoc_all: parent.nodoc_all || mode == :all
        )
        @containers << (node.location.start_line..node.location.end_line)
        visit(node.body, frame) if node.body
      end

      def visit_singleton_class(node, parent)
        mode = nodoc_mode(comments_for(node))
        frame = new_frame(
          owner: parent.owner,
          singleton: true,
          nodoc: parent.nodoc || !mode.nil?,
          nodoc_all: parent.nodoc_all || mode == :all
        )
        @containers << (node.location.start_line..node.location.end_line)
        visit(node.body, frame) if node.body
      end

      # Like class bodies, blocks such as "included do" start out public.
      def visit_block(node, parent)
        frame = new_frame(
          owner: parent.owner,
          singleton: parent.singleton,
          nodoc: parent.nodoc,
          nodoc_all: parent.nodoc_all
        )
        visit(node.body, frame) if node.body
      end

      def visit_def(node, frame)
        singleton = frame.singleton || !node.receiver.nil?
        visibility = if IMPLICITLY_PRIVATE.include?(node.name)
          :private
        elsif node.receiver
          :public
        else
          frame.visibility
        end

        add_entry(frame, node, node.name, singleton: singleton, visibility: visibility)
      end

      def visit_call(node, frame)
        return visit_children(node, frame) unless node.receiver.nil?

        if VISIBILITIES.include?(node.name)
          apply_visibility(node, frame, node.name, class_method: frame.singleton)
        elsif CLASS_VISIBILITIES.key?(node.name) && node.arguments
          apply_visibility(node, frame, CLASS_VISIBILITIES[node.name], class_method: true)
        elsif ATTRIBUTES.include?(node.name)
          add_attributes(node, frame)
        else
          visit_children(node, frame)
        end
      end

      def apply_visibility(node, frame, visibility, class_method:)
        arguments = node.arguments ? node.arguments.arguments : []

        if arguments.empty?
          frame.visibility = visibility
          return
        end

        arguments.each do |argument|
          case argument
          when Prism::SymbolNode, Prism::StringNode
            change_visibility(frame, argument.unescaped.to_sym, visibility, class_method)
          when Prism::ArrayNode
            argument.elements.each do |element|
              if element.is_a?(Prism::SymbolNode) || element.is_a?(Prism::StringNode)
                change_visibility(frame, element.unescaped.to_sym, visibility, class_method)
              end
            end
          else
            before = frame.entries.size
            visit(argument, frame)
            frame.entries[before..].each { |entry| entry.visibility = visibility }
          end
        end
      end

      def change_visibility(frame, name, visibility, class_method)
        singleton = class_method || frame.singleton
        entry = frame.entries.reverse_each.find { |e| e.name == name && e.singleton == singleton }
        entry.visibility = visibility if entry
      end

      def add_attributes(node, frame)
        node.arguments&.arguments&.each do |argument|
          next unless argument.is_a?(Prism::SymbolNode)

          add_entry(frame, node, argument.unescaped.to_sym, singleton: frame.singleton, visibility: frame.visibility)
        end
      end

      def add_entry(frame, node, name, singleton:, visibility:)
        comments = comments_for(node)

        # Inline RBS reads the type of an attribute only from a trailing comment.
        annotations = node.is_a?(Prism::CallNode) ? [trailing_comment(node)] : comments

        entry = Entry.new(
          path: @path,
          line: node.location.start_line,
          owner: frame.owner,
          name: name,
          singleton: singleton,
          visibility: visibility,
          nodoc: frame.nodoc || frame.nodoc_all || !nodoc_mode(comments).nil?,
          annotated: annotations.any? { |comment| ANNOTATION.match?(comment) }
        )

        frame.entries << entry
        @entries << entry
      end

      def comments_for(node)
        [*leading_comments(node), *trailing_comment(node)]
      end

      def leading_comments(node)
        comments = []

        above = node.location.start_line - 1
        while (comment = @comments[above]) && !comment.trailing?
          comments << comment.location.slice
          above -= 1
        end

        comments
      end

      def trailing_comment(node)
        comment = @comments[node.location.start_line]
        comment.location.slice if comment&.trailing?
      end

      # Returns nil, :nodoc, or :all.
      def nodoc_mode(comments)
        matches = comments.filter_map { |comment| NODOC.match(comment) }
        return nil if matches.empty?

        matches.any? { |match| match[:all] } ? :all : :nodoc
      end

      def constant_name(node)
        node.full_name
      rescue StandardError
        node.slice
      end

      def apply_stopdoc
        stops = @comments.select { |_, comment| STOPDOC.match?(comment.location.slice) }.keys
        return if stops.empty?

        starts = @comments.select { |_, comment| STARTDOC.match?(comment.location.slice) }.keys

        ranges = stops.map do |stop|
          container = @containers.select { |range| range.cover?(stop) }.min_by { |range| range.end - range.begin }
          stop..[starts.find { |start| start > stop }, container.end].compact.min
        end

        @entries.each do |entry|
          entry.nodoc ||= ranges.any? { |range| range.cover?(entry.line) }
        end
      end
  end

  def self.components
    Dir.children(ROOT).sort.select { |name| File.exist?(File.join(ROOT, name, "#{name}.gemspec")) }
  end

  def initialize(components: self.class.components, files: false, missing: false)
    @components = components
    @files = files
    @missing = missing
    @skipped = []
  end

  def run
    entries = {}
    @components.each { |component| entries[component] = entries_for(component) }
    counted = entries.transform_values { |list| list.select(&:counted?) }

    puts table(
      ["Component", "Public methods", "Annotated", "Pending", "Coverage"],
      counted.map { |component, list| summary_row(component, list) },
      footer: summary_row("Total", counted.values.flatten)
    )

    all = entries.values.flatten
    puts
    puts "Ignored: #{number(all.count { |e| e.visibility != :public })} private or protected, " \
         "#{number(all.count { |e| e.visibility == :public && e.nodoc })} nodoc'ed."

    counted.each { |component, list| print_files(component, list) } if @files
    counted.each { |component, list| print_missing(component, list) } if @missing

    unless @skipped.empty?
      warn
      warn "Skipped #{@skipped.size} file(s) with syntax errors:"
      @skipped.each { |path| warn "  #{relative(path)}" }
    end
  end

  private
    def entries_for(component)
      Dir.glob("#{ROOT}/#{component}/{lib,app}/**/*.rb").sort.flat_map do |path|
        analyzer = FileAnalyzer.new(path)
        if analyzer.analyze
          analyzer.entries
        else
          @skipped << path
          []
        end
      end
    end

    def summary_row(label, list)
      annotated = list.count(&:annotated)

      [
        label,
        number(list.size),
        number(annotated),
        number(list.size - annotated),
        percentage(annotated, list.size)
      ]
    end

    def print_files(component, list)
      rows = list.group_by(&:path).map do |path, methods|
        annotated = methods.count(&:annotated)
        [path, methods.size, annotated, methods.size - annotated]
      end

      rows = rows.sort_by { |path, _, _, pending| [-pending, path] }.map do |path, total, annotated, pending|
        [relative(path).delete_prefix("#{component}/"), number(total), number(annotated), number(pending), percentage(annotated, total)]
      end

      puts
      puts component
      puts table(["File", "Public methods", "Annotated", "Pending", "Coverage"], rows, left: 1)
    end

    def print_missing(component, list)
      pending = list.reject(&:annotated)
      return if pending.empty?

      puts
      puts "#{component}: #{pending.size} pending"
      pending.each { |entry| puts "  #{relative(entry.path)}:#{entry.line}  #{entry.label}" }
    end

    def relative(path)
      path.delete_prefix("#{ROOT}/")
    end

    def percentage(part, total)
      total.zero? ? "-" : format("%.1f%%", 100.0 * part / total)
    end

    def number(integer)
      integer.to_s.reverse.scan(/\d{1,3}/).join(",").reverse
    end

    def table(headers, rows, footer: nil, left: 1)
      all = [headers, *rows, *footer]
      widths = headers.each_index.map { |i| all.map { |row| row[i].to_s.length }.max }
      rule = "+#{widths.map { |width| "-" * (width + 2) }.join("+")}+"

      format_row = ->(row) do
        cells = row.each_with_index.map do |cell, i|
          i < left ? cell.to_s.ljust(widths[i]) : cell.to_s.rjust(widths[i])
        end
        "| #{cells.join(" | ")} |"
      end

      lines = [rule, format_row.(headers), rule, *rows.map(&format_row), rule]
      lines.push(format_row.(footer), rule) if footer
      lines.join("\n")
    end
end

options = { files: false, missing: false }

parser = OptionParser.new do |opts|
  opts.banner = "Usage: #{File.basename(__FILE__)} [options] [component ...]"
  opts.on("--files", "Also print a table per file") { options[:files] = true }
  opts.on("--missing", "List the public methods that are not annotated yet") { options[:missing] = true }
end

components = parser.parse(ARGV)
unknown = components - RBSProgress.components
abort "Unknown component(s): #{unknown.join(", ")}. Known: #{RBSProgress.components.join(", ")}" unless unknown.empty?

options[:components] = components unless components.empty?

RBSProgress.new(**options).run
