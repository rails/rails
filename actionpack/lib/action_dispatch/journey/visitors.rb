# frozen_string_literal: true

module ActionDispatch
  # :stopdoc:
  module Journey
    class Format
      ESCAPE_PATH    = ActiveSupport::Ractors.shareable_lambda { |value| Router::Utils.escape_path(value) }
      ESCAPE_SEGMENT = ActiveSupport::Ractors.shareable_lambda { |value| Router::Utils.escape_segment(value) }

      Parameter = Struct.new(:name, :escaper) do
        def escape(value); escaper.call value; end
      end

      PATH_PARAMETERS = {} # rubocop:disable Style/MutableConstant
      SEGMENT_PARAMETERS = {} # rubocop:disable Style/MutableConstant

      def self.required_path(symbol)
        PATH_PARAMETERS[symbol] ||= Parameter.new(symbol, ESCAPE_PATH).freeze
      end

      def self.required_segment(symbol)
        SEGMENT_PARAMETERS[symbol] ||= Parameter.new(symbol, ESCAPE_SEGMENT).freeze
      end

      GROUPS = {} # rubocop:disable Style/MutableConstant

      def self.group(parts)
        GROUPS[parts.freeze] ||= new(parts).freeze
      end

      def initialize(parts)
        @parts      = Journey.dedup_array(join_adjacent_literals(parts))
        @parameters = Journey.dedup_array(@parts.grep(Parameter))
      end

      def evaluate(hash)
        buffer = +""
        add_to(buffer, hash)
        buffer
      end

      # Appends this format's expansion to +buffer+ - or nothing at all when
      # a parameter is missing, which is how an optional group whose
      # parameter is absent drops out of the generated path. Building into a
      # shared buffer avoids the intermediate arrays and strings a
      # join-based evaluation allocates on every generated URL.
      protected def add_to(buffer, hash)
        return if @parameters.any? { |parameter| hash[parameter.name].nil? }

        @parts.each do |part|
          case part
          when String
            buffer << part
          when Journey::Format
            part.add_to(buffer, hash)
          else
            buffer << part.escape(hash[part.name])
          end
        end
      end

      private
        # Joins adjacent literals, so "/", "posts", "/" is appended as one "/posts/".
        def join_adjacent_literals(parts)
          parts.each_with_object([]) do |part, joined|
            if String === part && String === joined.last
              joined[-1] = -(joined.last + part)
            else
              joined << part
            end
          end
        end
    end

    module Visitors # :nodoc:
      class Visitor # :nodoc:
        DISPATCH_CACHE = {} # rubocop:disable Style/MutableConstant

        def accept(node)
          visit(node)
        end

        private
          def visit(node)
            send(DISPATCH_CACHE[node.type], node)
          end

          def binary(node)
            visit(node.left)
            visit(node.right)
          end
          def visit_CAT(n); binary(n); end

          def nary(node)
            node.children.each { |c| visit(c) }
          end
          def visit_OR(n); nary(n); end

          def unary(node)
            visit(node.left)
          end
          def visit_GROUP(n); unary(n); end
          def visit_STAR(n); unary(n); end

          def terminal(node); end
          def visit_LITERAL(n); terminal(n); end
          def visit_SYMBOL(n);  terminal(n); end
          def visit_SLASH(n);   terminal(n); end
          def visit_DOT(n);     terminal(n); end

          private_instance_methods(false).each do |pim|
            next unless pim =~ /^visit_(.*)$/
            DISPATCH_CACHE[$1.to_sym] = pim
          end
      end

      class FunctionalVisitor # :nodoc:
        DISPATCH_CACHE = {} # rubocop:disable Style/MutableConstant

        def accept(node, seed)
          visit(node, seed)
        end

        def visit(node, seed)
          send(DISPATCH_CACHE[node.type], node, seed)
        end

        def binary(node, seed)
          visit(node.right, visit(node.left, seed))
        end
        def visit_CAT(n, seed); binary(n, seed); end

        def nary(node, seed)
          node.children.inject(seed) { |s, c| visit(c, s) }
        end
        def visit_OR(n, seed); nary(n, seed); end

        def unary(node, seed)
          visit(node.left, seed)
        end
        def visit_GROUP(n, seed); unary(n, seed); end
        def visit_STAR(n, seed); unary(n, seed); end

        def terminal(node, seed);   seed; end
        def visit_LITERAL(n, seed); terminal(n, seed); end
        def visit_SYMBOL(n, seed);  terminal(n, seed); end
        def visit_SLASH(n, seed);   terminal(n, seed); end
        def visit_DOT(n, seed);     terminal(n, seed); end

        instance_methods(false).each do |pim|
          next unless pim.start_with?("visit_")
          DISPATCH_CACHE[pim.name.delete_prefix("visit_").to_sym] = pim
        end
      end

      class FormatBuilder < Visitor # :nodoc:
        def accept(node); Journey::Format.new(super); end
        def terminal(node); [node.left]; end

        def binary(node)
          visit(node.left) + visit(node.right)
        end

        def visit_GROUP(n); [Journey::Format.group(unary(n))]; end

        def visit_STAR(n)
          [Journey::Format.required_path(n.left.to_sym)]
        end

        def visit_SYMBOL(n)
          [Journey::Format.required_segment(n.to_sym)]
        end
      end

      # Loop through the requirements AST.
      class Each < FunctionalVisitor # :nodoc:
        def visit(node, block)
          block.call(node)
          super
        end

        INSTANCE = new
      end

      class String # :nodoc:
        def accept(node, seed)
          case node.type
          when :DOT
            seed << node.left
          when :LITERAL
            seed << node.left
          when :SYMBOL
            seed << node.left
          when :SLASH
            seed << node.left
          when :CAT
            accept(node.right, accept(node.left, seed))
          when :STAR
            accept(node.left, seed)
          when :OR
            last_child = node.children.last
            node.children.each do |c|
              accept(c, seed)
              seed << "|" unless last_child == c
            end
            seed
          when :GROUP
            accept(node.left, seed << "(") << ")"
          else
            raise "Unknown node type: #{node.type}"
          end
        end

        INSTANCE = new
      end

      # class String < FunctionalVisitor # :nodoc:
      #   private
      #     def binary(node, seed)
      #       visit(node.right, visit(node.left, seed))
      #     end
      #
      #     def nary(node, seed)
      #       last_child = node.children.last
      #       node.children.inject(seed) { |s, c|
      #         string = visit(c, s)
      #         string << "|" unless last_child == c
      #         string
      #       }
      #     end
      #
      #     def terminal(node, seed)
      #       seed + node.left
      #     end
      #
      #     def visit_GROUP(node, seed)
      #       visit(node.left, seed.dup << "(") << ")"
      #     end
      #
      #     INSTANCE = new
      # end

      class Dot < FunctionalVisitor # :nodoc:
        def initialize
          @nodes = []
          @edges = []
        end

        def accept(node, seed = [[], []])
          super
          nodes, edges = seed
          <<-eodot
  digraph parse_tree {
    size="8,5"
    node [shape = none];
    edge [dir = none];
    #{nodes.join "\n"}
    #{edges.join("\n")}
  }
          eodot
        end

        private
          def binary(node, seed)
            seed.last.concat node.children.map { |c|
              "#{node.object_id} -> #{c.object_id};"
            }
            super
          end

          def nary(node, seed)
            seed.last.concat node.children.map { |c|
              "#{node.object_id} -> #{c.object_id};"
            }
            super
          end

          def unary(node, seed)
            seed.last << "#{node.object_id} -> #{node.left.object_id};"
            super
          end

          def visit_GROUP(node, seed)
            seed.first << "#{node.object_id} [label=\"()\"];"
            super
          end

          def visit_CAT(node, seed)
            seed.first << "#{node.object_id} [label=\"○\"];"
            super
          end

          def visit_STAR(node, seed)
            seed.first << "#{node.object_id} [label=\"*\"];"
            super
          end

          def visit_OR(node, seed)
            seed.first << "#{node.object_id} [label=\"|\"];"
            super
          end

          def terminal(node, seed)
            value = node.left

            seed.first << "#{node.object_id} [label=\"#{value}\"];"
            seed
          end
          INSTANCE = new
      end
    end
  end
  # :startdoc:
end
