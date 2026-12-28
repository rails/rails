# frozen_string_literal: true

require "abstract_unit"
require "support/system_helper"

class PendingResponsesTest < ActiveSupport::TestCase
  PendingResponses = ActionDispatch::SystemTesting::PendingResponses

  test "a response is pending until its body is closed" do
    _, _, body = PendingResponses.new(->(env) { [200, {}, ["ok"]] }).call({})

    assert_predicate PendingResponses, :any?
    body.close
    assert_not_predicate PendingResponses, :any?
  end

  test "a response is not pending when the application raises" do
    app = PendingResponses.new(->(env) { raise "boom" })

    assert_raises(RuntimeError) { app.call({}) }
    assert_not_predicate PendingResponses, :any?
  end

  test "a hijacked response is not pending" do
    PendingResponses.new(->(env) { [101, {}, []] }).call({})
    PendingResponses.new(->(env) { [200, {}, []] }).call({ "rack.hijack_io" => true })
    PendingResponses.new(->(env) { [200, { "rack.hijack" => ->(io) { } }, []] }).call({})

    assert_not_predicate PendingResponses, :any?
  end

  test "a response is pending until the server reports it finished when it can" do
    env = { "rack.response_finished" => [] }
    _, _, body = PendingResponses.new(->(env) { [200, {}, ["ok"]] }).call(env)

    body.close if body.respond_to?(:close)
    assert_predicate PendingResponses, :any?

    env["rack.response_finished"].each { |callback| callback.call(env, 200, {}, nil) }
    assert_not_predicate PendingResponses, :any?
  end

  test "wait returns once every body is closed" do
    _, _, body = PendingResponses.new(->(env) { [200, {}, ["ok"]] }).call({})
    closer = Thread.new { sleep 0.05; body.close }

    PendingResponses.wait(5)
    assert_not_predicate PendingResponses, :any?
  ensure
    closer&.join
  end

  test "wait raises when a response does not finish in time and forgets it" do
    _, _, body = PendingResponses.new(->(env) { [200, {}, ["ok"]] }).call({ "PATH_INFO" => "/events" })

    error = assert_raises(RuntimeError) { PendingResponses.wait(0.01) }
    assert_equal "Responses did not finish in 0.01 seconds: /events", error.message
    assert_not_predicate PendingResponses, :any?

    body.close
    assert_not_predicate PendingResponses, :any?
  end
end

class PendingResponsesTeardownTest < DrivenByRackTest
  PendingResponses = ActionDispatch::SystemTesting::PendingResponses

  test "teardown waits for a response that is still streaming" do
    _, _, body = PendingResponses.new(->(env) { [200, {}, ["ok"]] }).call({})
    assert_predicate PendingResponses, :any?

    assert_called(PendingResponses, :wait) do
      after_teardown
    end
  ensure
    body&.close
  end

  test "teardown waits for a response that is still streaming when resetting the sessions raises" do
    _, _, body = PendingResponses.new(->(env) { [200, {}, ["ok"]] }).call({})
    assert_predicate PendingResponses, :any?

    Capybara.stub(:reset_sessions!, -> { raise "server error" }) do
      assert_called(PendingResponses, :wait) do
        error = assert_raises(RuntimeError) { after_teardown }
        assert_equal "server error", error.message
      end
    end
  ensure
    body&.close
  end
end
