# frozen_string_literal: true

require_relative "abstract_unit"

module ActiveSupport
  class DeadlineTest < TestCase
    setup do
      @started_at = 1.0
      stub_monotonic_time(@started_at) do
        @deadline = Deadline.new(5)
      end
    end

    test "#clamp returns maximum if it doesn't exceed the deadline" do
      stub_monotonic_time(@started_at) do
        assert_equal 3.0, @deadline.clamp(3)
      end
    end

    test "#clamp returns the remaining time if the maximum exceed the deadline" do
      stub_monotonic_time(@started_at + 3.0) do
        assert_equal 2.0, @deadline.clamp(3)
      end
    end

    test "#clamp raises if the minimum exceeds the deadline" do
      stub_monotonic_time(@started_at + 3.0) do
        assert_raises Deadline::Exceeded do
          @deadline.clamp(5, minimum: 3)
        end
      end

      stub_monotonic_time(@started_at + 6.0) do
        assert_raises Deadline::Exceeded do
          @deadline.clamp(5)
        end
      end

      stub_monotonic_time(@started_at + 6.0) do
        custom_error = Class.new(StandardError)
        assert_raises custom_error do
          @deadline.clamp(5, error: custom_error)
        end
      end
    end

    test "allow zero and negative timeout" do
      # Useful for testing
      stub_monotonic_time(@started_at) do
        deadline = Deadline.new(0)
        assert_raises Deadline::Exceeded do
          deadline.clamp(1)
        end

        deadline = Deadline.new(-1)
        assert_raises Deadline::Exceeded do
          deadline.clamp(1)
        end
      end
    end

    test "#clamp treats a nil maximum as unlimited" do
      stub_monotonic_time(@started_at + 3.0) do
        assert_equal 2.0, @deadline.clamp(nil)
      end
    end

    test "#remaining returns the time left before the deadline" do
      stub_monotonic_time(@started_at + 3.0) do
        assert_equal 2.0, @deadline.remaining
      end
    end

    test "#remaining raises once the deadline is exceeded" do
      stub_monotonic_time(@started_at + 6.0) do
        assert_raises(Deadline::Exceeded) { @deadline.remaining }

        custom_error = Class.new(StandardError)
        assert_raises(custom_error) { @deadline.remaining(error: custom_error) }
      end
    end

    test "#remaining raises if less than the minimum is left" do
      stub_monotonic_time(@started_at + 3.0) do
        assert_raises(Deadline::Exceeded) { @deadline.remaining(minimum: 3) }
      end
    end

    test "#check! returns the deadline while time is left" do
      stub_monotonic_time(@started_at + 3.0) do
        assert_same @deadline, @deadline.check!
      end
    end

    test "#check! raises once the deadline is exceeded" do
      stub_monotonic_time(@started_at + 6.0) do
        assert_raises(Deadline::Exceeded) { @deadline.check! }

        custom_error = Class.new(StandardError)
        assert_raises(custom_error) { @deadline.check!(error: custom_error) }
      end
    end

    test "#check! raises if less than the minimum is left" do
      stub_monotonic_time(@started_at + 3.0) do
        assert_raises(Deadline::Exceeded) { @deadline.check!(minimum: 3) }
      end
    end

    test "#exceeded? is false while time is left" do
      stub_monotonic_time(@started_at + 3.0) do
        assert_not_predicate @deadline, :exceeded?
      end
    end

    test "#exceeded? is true once the deadline is exceeded" do
      stub_monotonic_time(@started_at + 5.0) do
        assert_predicate @deadline, :exceeded?
      end
    end

    test "#exceeded? is true if less than the minimum is left" do
      stub_monotonic_time(@started_at + 3.0) do
        assert @deadline.exceeded?(minimum: 3)
        assert_not @deadline.exceeded?(minimum: 1)
      end
    end

    test "#close makes further uses raise even with time remaining" do
      stub_monotonic_time(@started_at) do
        assert_nil @deadline.close

        assert_raises(Deadline::Exceeded) { @deadline.clamp(1) }
        assert_raises(Deadline::Exceeded) { @deadline.remaining }
        assert_raises(Deadline::Exceeded) { @deadline.check! }
        assert_predicate @deadline, :exceeded?
      end
    end

    test "Null#clamp always returns the maximum" do
      assert_equal 1_000.0, Deadline::Null.clamp(1_000)
      assert_nil Deadline::Null.clamp(nil)
    end

    test "Null never expires" do
      custom_error = Class.new(StandardError)

      assert_equal Float::INFINITY, Deadline::Null.remaining
      assert_equal Float::INFINITY, Deadline::Null.remaining(minimum: 1, error: custom_error)
      assert_same Deadline::Null, Deadline::Null.check!
      assert_same Deadline::Null, Deadline::Null.check!(minimum: 1, error: custom_error)
      assert_equal 5.0, Deadline::Null.clamp(5, minimum: 1, error: custom_error)

      assert_not_predicate Deadline::Null, :exceeded?
      assert_not Deadline::Null.exceeded?(minimum: 1)

      Deadline::Null.close
      assert_same Deadline::Null, Deadline::Null.check!
      assert_not_predicate Deadline::Null, :exceeded?
    end

    test "Exceeded is a Deadline::Error" do
      assert_kind_of Deadline::Error, Deadline::Exceeded.new
    end

    private
      def stub_monotonic_time(fake_time, &block)
        real_clock_gettime = Process.method(:clock_gettime)
        Process.stub(:clock_gettime, ->(clock_id, *args) {
          if clock_id == Process::CLOCK_MONOTONIC
            fake_time
          else
            real_clock_gettime.call(clock_id, *args)
          end
        }, &block)
      end
  end
end
