# frozen_string_literal: true

require "abstract_unit"

module ActionDispatch
  module Journey
    module Definition
      class TestScanner < ActiveSupport::TestCase
        def setup
          @scanner = Scanner.new
        end

        CASES = [
          ["/",       [:SLASH]],
          ["*omg",    [:STAR]],
          ["/page",   [:SLASH, :LITERAL]],
          ["/page!",  [:SLASH, :LITERAL]],
          ["/page$",  [:SLASH, :LITERAL]],
          ["/page&",  [:SLASH, :LITERAL]],
          ["/page'",  [:SLASH, :LITERAL]],
          ["/page*",  [:SLASH, :LITERAL]],
          ["/page+",  [:SLASH, :LITERAL]],
          ["/page,",  [:SLASH, :LITERAL]],
          ["/page;",  [:SLASH, :LITERAL]],
          ["/page=",  [:SLASH, :LITERAL]],
          ["/page@",  [:SLASH, :LITERAL]],
          ['/page\:', [:SLASH, :LITERAL]],
          ['/page\(', [:SLASH, :LITERAL]],
          ['/page\)', [:SLASH, :LITERAL]],
          ["/~page",  [:SLASH, :LITERAL]],
          ["/pa-ge",  [:SLASH, :LITERAL]],
          ["/:page",  [:SLASH, :SYMBOL]],
          ["/:page|*foo", [
                            :SLASH,
                            :SYMBOL,
                            :OR,
                            :STAR
                          ]],
          ["/(:page)", [
                        :SLASH,
                        :LPAREN,
                        :SYMBOL,
                        :RPAREN,
                      ]],
          ["(/:action)", [
                          :LPAREN,
                          :SLASH,
                          :SYMBOL,
                          :RPAREN,
                         ]],
          ["(())", [
                    :LPAREN,
                    :LPAREN,
                    :RPAREN,
                    :RPAREN,
                  ]],
          ["(.:format)", [
                          :LPAREN,
                          :DOT,
                          :SYMBOL,
                          :RPAREN,
                        ]],
          ["/sort::sort", [
                           :SLASH,
                           :LITERAL,
                           :LITERAL,
                           :SYMBOL
                         ]],
          ["/foo:", [
                     :SLASH,
                     :LITERAL,
                     :LITERAL
                   ]],
          ["/foo:-bar", [
                         :SLASH,
                         :LITERAL,
                         :LITERAL,
                         :LITERAL
                       ]],
          ["/*", [
                  :SLASH,
                  :LITERAL
                ]],
          ["/*-bar", [
                      :SLASH,
                      :LITERAL
                    ]],
        ].freeze

        CASES.each do |pattern, expected_tokens|
          test "Scanning `#{pattern}`" do
            @scanner.scan_setup pattern
            assert_tokens expected_tokens, @scanner, pattern
          end
        end

        test "Scanning returns the strings of symbols, stars, and literals" do
          assert_equal [
            [:SLASH, nil],
            [:SYMBOL, ":post_id"],
            [:SLASH, nil],
            [:STAR, "*path"],
            [:LPAREN, nil],
            [:DOT, nil],
            [:SYMBOL, ":format"],
            [:RPAREN, nil],
            [:SLASH, nil],
            [:LITERAL, "a-b:c(d)"],
          ], scan('/:post_id/*path(.:format)/a-b\:c\(d\)')
        end

        test "Scanning non-ASCII characters" do
          assert_equal [
            [:SLASH, nil],
            [:LITERAL, "é"],
            [:LITERAL, "😀"],
            [:SYMBOL, ":id"],
          ], scan("/é😀:id")

          # The second byte of "ソ" in Shift_JIS is a backslash.
          tokens = scan("/ソ\\:id".encode(Encoding::Shift_JIS))
          assert_equal [:SLASH, :LITERAL, :LITERAL], tokens.map(&:first)
          assert_equal ["ソ", ":id"], tokens.drop(1).map { |(_, string)| string.encode(Encoding::UTF_8) }
          assert_equal [Encoding::Shift_JIS], tokens.drop(1).map { |(_, string)| string.encoding }.uniq
        end

        test "Scanning a newline" do
          assert_equal [
            [:SLASH, nil],
            [:LITERAL, "a"],
            [:LITERAL, "\n"],
            [:LITERAL, "b"],
          ], scan("/a\nb")
        end

        test "Scanning an invalid byte sequence raises" do
          error = assert_raises(ArgumentError) { scan("/a\xFF") }
          assert_equal "invalid byte sequence in UTF-8", error.message
        end

        test "Scanning an encoding that isn't ASCII-compatible raises" do
          assert_raises(Encoding::CompatibilityError) { scan("/:id".encode(Encoding::UTF_16LE)) }
        end

        private
          def scan(pattern)
            @scanner.scan_setup pattern
            tokens = []
            while token = @scanner.next_token
              string = case token
              when :SYMBOL, :STAR then @scanner.last_string
              when :LITERAL then @scanner.last_literal
              end
              tokens << [token, string]
            end
            tokens
          end

          def assert_tokens(expected_tokens, scanner, pattern)
            actual_tokens = []
            while token = scanner.next_token
              actual_tokens << token
            end
            assert_equal expected_tokens, actual_tokens, "Wrong tokens for `#{pattern}`"
          end
      end
    end
  end
end
