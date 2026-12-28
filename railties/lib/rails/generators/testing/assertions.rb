# frozen_string_literal: true

module Rails
  module Generators
    module Testing
      module Assertions
        # Asserts a given file exists. You need to supply an absolute path or a path relative
        # to the configured destination:
        #
        # ```
        # assert_file "config/environment.rb"
        # ```
        #
        # You can also give extra arguments. If the argument is a regexp, it will check if the
        # regular expression matches the given file content. If it's a string, it compares the
        # file with the given string:
        #
        # ```
        # assert_file "config/environment.rb", /initialize/
        # ```
        #
        # Finally, when a block is given, it yields the file content:
        #
        # ```
        # assert_file "app/controllers/products_controller.rb" do |controller|
        #   assert_instance_method :index, controller do |index|
        #     assert_match(/Product\.all/, index)
        #   end
        # end
        # ```
        def assert_file(relative, *contents)
          absolute = File.expand_path(relative, destination_root)
          assert File.exist?(absolute), "Expected file #{relative.inspect} to exist, but does not"

          read = File.read(absolute) if block_given? || !contents.empty?
          assert_nothing_raised { yield read } if block_given?

          contents.each do |content|
            case content
            when String
              assert_equal content, read
            when Regexp
              assert_match content, read
            end
          end
        end
        alias :assert_directory :assert_file

        # Asserts a given file does not exist. You need to supply an absolute path or a
        # path relative to the configured destination:
        #
        # ```
        # assert_no_file "config/random.rb"
        # ```
        def assert_no_file(relative)
          absolute = File.expand_path(relative, destination_root)
          assert !File.exist?(absolute), "Expected file #{relative.inspect} to not exist, but does"
        end
        alias :assert_no_directory :assert_no_file

        # Asserts a given migration exists. You need to supply an absolute path or a
        # path relative to the configured destination:
        #
        # ```
        # assert_migration "db/migrate/create_products.rb"
        # ```
        #
        # This method manipulates the given path and tries to find any migration which
        # matches the migration name. For example, the call above is converted to:
        #
        # ```
        # assert_file "db/migrate/003_create_products.rb"
        # ```
        #
        # Consequently, assert_migration accepts the same arguments has assert_file.
        def assert_migration(relative, *contents, &block)
          file_name = migration_file_name(relative)
          assert file_name, "Expected migration #{relative} to exist, but was not found"
          assert_file file_name, *contents, &block
        end

        # Asserts a given migration does not exist. You need to supply an absolute path or a
        # path relative to the configured destination:
        #
        # ```
        # assert_no_migration "db/migrate/create_products.rb"
        # ```
        def assert_no_migration(relative)
          file_name = migration_file_name(relative)
          assert_nil file_name, "Expected migration #{relative} to not exist, but found #{file_name}"
        end

        # Asserts the given class method exists in the given content. This method does not detect
        # class methods inside (class << self), only class methods which starts with "self.".
        # When a block is given, it yields the content of the method.
        #
        # ```
        # assert_migration "db/migrate/create_products.rb" do |migration|
        #   assert_class_method :up, migration do |up|
        #     assert_match(/create_table/, up)
        #   end
        # end
        # ```
        def assert_class_method(method, content, &block)
          assert_instance_method "self.#{method}", content, &block
        end

        # Asserts the given method exists in the given content. When a block is given,
        # it yields the content of the method.
        #
        # ```
        # assert_file "app/controllers/products_controller.rb" do |controller|
        #   assert_instance_method :index, controller do |index|
        #     assert_match(/Product\.all/, index)
        #   end
        # end
        # ```
        def assert_instance_method(method, content)
          assert content =~ /(\s+)def #{method}(\(.+\))?(.*?)\n\1end/m, "Expected to have method #{method}"
          assert_nothing_raised { yield $3.strip } if block_given?
        end
        alias :assert_method :assert_instance_method

        # Asserts the given attribute type gets translated to a field type
        # properly:
        #
        # ```
        # assert_field_type :date, :date_select
        # ```
        def assert_field_type(attribute_type, field_type)
          assert_equal(field_type, create_generated_attribute(attribute_type).field_type)
        end

        # Asserts the given attribute type gets a proper default value:
        #
        # ```
        # assert_field_default_value :string, "MyString"
        # ```
        def assert_field_default_value(attribute_type, value)
          if value.nil?
            assert_nil(create_generated_attribute(attribute_type).default)
          else
            assert_equal(value, create_generated_attribute(attribute_type).default)
          end
        end

        # Asserts a given initializer exists. You need to supply a path relative
        # to the `config/initializers/` directory.
        #
        # ```
        # assert_initializer "mail_interceptors.rb"
        # ```
        #
        # You can also give extra arguments. If the argument is a regexp, it will check if the
        # regular expression matches the given file content. If it's a string, it compares the
        # file with the given string:
        #
        # ```
        # assert_initializer "mail_interceptors.rb", /SandboxEmailInterceptor/
        # ```
        #
        # Finally, when a block is given, it yields the file content:
        #
        # ```
        # assert_initializer "mail_interceptors.rb" do |initializer|
        #   assert_match(/SandboxEmailInterceptor/, initializer)
        # end
        # ```
        def assert_initializer(name, *contents, &block)
          assert_file("config/initializers/#{name}", *contents, &block)
        end

        # Asserts that the `Gemfile` declares the given gem.
        #
        # ```
        # assert_gem "rails"
        # ```
        #
        # An optional second argument can be passed to constrain the assertion:
        #
        # ```
        # assert_gem "rails", "~> 8.0.0"
        # assert_gem "rails", ["> 6.1", "<=8.0.0"]
        # assert_gem "rails", github: "rails/rails", branch: "main"
        # ```
        def assert_gem(name, constraint = nil)
          assert_gems(name => constraint)
        end

        # Asserts that the `Gemfile` at the generator destination declares each
        # of the given gems. Matches `gem` calls with literal names without
        # evaluating the file or following `eval_gemfile`.
        #
        # ```
        # assert_gems "rails", "propshaft"
        # ```
        #
        # Pass a hash to match the exact list of version strings or a subset of
        # the literal options on a declaration. Option order does not matter.
        # Option values can be strings, symbols, booleans, `nil`, or arrays of
        # those values.
        #
        # ```
        # assert_gems rails: "~> 8.0.0"
        # assert_gems rails: ["> 6.1", "<=8.0.0"]
        # assert_gems rails: {github: "rails/rails", branch: "main"}
        # ```
        #
        # Both styles can be combined in a single call:
        #
        # ```
        # assert_gems "propshaft", rails: "~> 8.0.0"
        # ```
        def assert_gems(*names)
          constraints = names.extract_options!.transform_keys(&:to_s)
          declarations = gemfile_declarations

          names.map(&:to_s).index_with { nil }.merge(constraints).each do |name, constraint|
            matches = declarations.fetch(name, []).any? do |arguments|
              gem_declaration_matches?(arguments, constraint)
            end
            expected = constraint.nil? ? name.inspect : "#{name.inspect} with #{constraint.inspect}"
            assert matches, "Expected the Gemfile to declare #{expected}"
          end
        end

        # Asserts that the `Gemfile` does not declare any of the given gems.
        # Uses the same literal declaration matching as `assert_gems`.
        #
        # ```
        # assert_no_gems "sprockets", "sprockets-rails"
        # ```
        def assert_no_gems(*names)
          declarations = gemfile_declarations
          names.each do |name|
            assert_not declarations.key?(name.to_s), "Expected the Gemfile not to declare #{name.inspect}"
          end
        end
        alias_method :assert_no_gem, :assert_no_gems

        private
          def gemfile_declarations
            require "prism"

            declarations = Hash.new { |hash, name| hash[name] = [] }
            assert_file "Gemfile" do |content|
              result = Prism.parse(content)
              assert result.success?, "Expected the Gemfile to be valid Ruby: #{result.errors.map(&:message).join(", ")}"

              nodes = [result.value]
              while node = nodes.pop
                nodes.concat(node.compact_child_nodes)
                next unless node.is_a?(Prism::CallNode) && node.name == :gem && node.receiver.nil?

                name, *arguments = node.arguments&.arguments
                declarations[name.unescaped] << arguments if name.is_a?(Prism::StringNode)
              end
            end
            declarations
          end

          def gem_declaration_matches?(arguments, constraint)
            options = arguments.last
            has_options = options.is_a?(Prism::KeywordHashNode) || options.is_a?(Prism::HashNode)

            case constraint
            when nil
              true
            when String, Array
              versions = has_options ? arguments[0...-1] : arguments
              versions = versions.first.elements if versions.one? && versions.first.is_a?(Prism::ArrayNode)
              expected = Array(constraint)
              versions.size == expected.size && versions.zip(expected).all? do |node, version|
                node.is_a?(Prism::StringNode) && node.unescaped == version
              end
            when Hash
              return false unless has_options

              values = {}
              options.elements.each do |element|
                return false unless element.is_a?(Prism::AssocNode)

                key = element.key
                return false unless key.is_a?(Prism::SymbolNode) || key.is_a?(Prism::StringNode)

                values[key.unescaped] = element.value
              end
              constraint.all? { |key, value| gem_option_matches?(values[key.to_s], value) }
            else
              false
            end
          end

          def gem_option_matches?(node, value)
            case value
            when String then node.is_a?(Prism::StringNode) && node.unescaped == value
            when Symbol then node.is_a?(Prism::SymbolNode) && node.unescaped == value.to_s
            when true then node.is_a?(Prism::TrueNode)
            when false then node.is_a?(Prism::FalseNode)
            when nil then node.is_a?(Prism::NilNode)
            when Array
              node.is_a?(Prism::ArrayNode) && node.elements.size == value.size &&
                node.elements.zip(value).all? { |element, expected| gem_option_matches?(element, expected) }
            else
              false
            end
          end
      end
    end
  end
end
