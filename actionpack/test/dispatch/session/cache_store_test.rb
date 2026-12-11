# frozen_string_literal: true

require "abstract_unit"
require_relative "store_shared_tests"

class CacheStoreTest < ActionDispatch::IntegrationTest
  include StoreSharedTests

  singleton_class.attr_accessor :app_under_test

  class LocallyCachedStore < ActiveSupport::Cache::Store
    prepend ActiveSupport::Cache::Strategy::LocalCache

    attr_accessor :deserialized_entries

    def initialize
      super
      @data = {}
      @deserialized_entries = 0
    end

    private
      def read_entry(key, **options)
        deserialize_entry(read_serialized_entry(key, **options), **options)
      end

      def read_serialized_entry(key, **)
        @data[key]
      end

      def write_entry(key, entry, **options)
        @data[key] = serialize_entry(entry, **options)
        true
      end

      def delete_entry(key, **)
        !!@data.delete(key)
      end

      # Like the Redis and Memcached stores, return a raw read as stored.
      def deserialize_entry(payload, raw: false, **)
        return ActiveSupport::Cache::Entry.new(payload) if raw && payload

        @deserialized_entries += 1 if payload
        super(payload)
      end
  end

  def self.log_out(request)
    cookie = request.get_header("HTTP_COOKIE")
    Thread.new { Rack::MockRequest.new(app_under_test).get("/call_reset_session", "HTTP_COOKIE" => cookie) }.join
  end

  class TestController < ActionController::Base
    def no_session_access
      head :ok
    end

    def set_session_value
      session[:foo] = "bar"
      head :ok
    end

    def set_serialized_session_value
      session[:foo] = SessionAutoloadTest::Foo.new
      head :ok
    end

    def get_session_value
      render plain: "foo: #{session[:foo].inspect}"
    end

    def get_session_id
      render plain: "#{request.session.id.public_id}"
    end

    def read_session_while_another_request_logs_out
      session[:foo]
      CacheStoreTest.log_out(request)
      head :ok
    end

    def write_session_while_another_request_logs_out
      session[:foo]
      CacheStoreTest.log_out(request)
      session[:foo] = "baz"
      head :ok
    end

    def get_reset_session_value
      render plain: "bar: #{session[:bar].inspect}"
    end

    def call_reset_session
      session[:bar]
      reset_session
      session[:bar] = "baz"
      head :ok
    end
  end

  def test_setting_and_getting_session_value
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]

      get "/get_session_value"
      assert_response :success
      assert_equal 'foo: "bar"', response.body
    end
  end

  def test_getting_nil_session_value
    with_test_route_set do
      get "/get_session_value"
      assert_response :success
      assert_equal "foo: nil", response.body
    end
  end

  def test_getting_session_value_after_session_reset
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]
      session_cookie = cookies.get_cookie(SessionKey)

      get "/call_reset_session"
      assert_response :success
      assert_not_equal [], headers["Set-Cookie"]

      cookies << session_cookie # replace our new session_id with our old, pre-reset session_id

      get "/get_session_value"
      assert_response :success
      assert_equal "foo: nil", response.body, "data for this session should have been obliterated from cache"
    end
  end

  def test_session_logged_out_during_a_request_stays_logged_out
    @cache = LocallyCachedStore.new

    with_test_route_set do
      get "/set_session_value"
      session_cookie = cookies.get_cookie(SessionKey)

      get "/read_session_while_another_request_logs_out"
      assert_response :success

      cookies << session_cookie

      get "/get_session_value"
      assert_equal "foo: nil", response.body
    end
  end

  def test_session_logged_out_during_a_writing_request_stays_logged_out
    @cache = LocallyCachedStore.new

    with_test_route_set do
      get "/set_session_value"
      session_cookie = cookies.get_cookie(SessionKey)

      get "/write_session_while_another_request_logs_out"
      assert_response :success

      cookies << session_cookie

      get "/get_session_value"
      assert_equal "foo: nil", response.body
    end
  end

  def test_session_logged_out_during_a_request_does_not_resend_its_cookie
    @cache = LocallyCachedStore.new
    cookie_options(expire_after: 1.hour)

    with_test_route_set do
      get "/set_session_value"

      get "/read_session_while_another_request_logs_out"
      assert_response :success
      assert_nil headers["Set-Cookie"]
    end
  end

  def test_checking_that_a_loaded_session_still_exists_does_not_deserialize_it_again
    @cache = LocallyCachedStore.new

    with_test_route_set do
      get "/set_session_value"
      @cache.deserialized_entries = 0

      get "/get_session_value"
      assert_equal 'foo: "bar"', response.body
      assert_equal 1, @cache.deserialized_entries
    end
  end

  def test_session_reset_by_the_request_is_saved_under_the_new_id
    with_test_route_set do
      get "/set_session_value"
      old_session_id = cookies[SessionKey]

      get "/call_reset_session"
      assert_response :success
      assert_not_equal old_session_id, cookies[SessionKey]

      get "/get_reset_session_value"
      assert_equal 'bar: "baz"', response.body
    end
  end

  def test_getting_from_nonexistent_session
    with_test_route_set do
      get "/get_session_value"
      assert_response :success
      assert_equal "foo: nil", response.body
      assert_nil cookies[SessionKey], "should only create session on write, not read"
    end
  end

  def test_setting_session_value_after_session_reset
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]
      session_id = cookies[SessionKey]

      get "/call_reset_session"
      assert_response :success
      assert_not_equal [], headers["Set-Cookie"]
      assert_not_nil headers["Set-Cookie"]

      get "/get_session_value"
      assert_response :success
      assert_equal "foo: nil", response.body

      get "/get_session_id"
      assert_response :success
      assert_not_equal session_id, response.body
    end
  end

  def test_getting_session_id
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]
      session_id = cookies[SessionKey]

      get "/get_session_id"
      assert_response :success
      assert_equal session_id, response.body, "should be able to read session id without accessing the session hash"
    end
  end

  def test_deserializes_unloaded_class
    with_test_route_set do
      with_autoload_path "session_autoload_test" do
        get "/set_serialized_session_value"
        assert_response :success
        assert cookies[SessionKey]
      end
      with_autoload_path "session_autoload_test" do
        get "/get_session_id"
        assert_response :success
      end
      with_autoload_path "session_autoload_test" do
        get "/get_session_value"
        assert_response :success
        assert_equal 'foo: #<SessionAutoloadTest::Foo bar:"baz">', response.body, "should auto-load unloaded class"
      end
    end
  end

  def test_doesnt_write_session_cookie_if_session_id_is_already_exists
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]

      get "/get_session_value"
      assert_response :success
      assert_nil headers["Set-Cookie"], "should not resend the cookie again if session_id cookie is already exists"
    end
  end

  def test_prevents_session_fixation
    with_test_route_set do
      sid = Rack::Session::SessionId.new("0xhax")
      assert_nil @cache.read(cache_key(sid.private_id))

      cookies[SessionKey] = sid.public_id
      get "/set_session_value"

      assert_response :success
      assert_not_nil cookies[SessionKey]
      assert_not_equal sid.public_id, cookies[SessionKey]
      assert_nil @cache.read(cache_key(sid.private_id))
      assert_equal(
        { "foo" => "bar" },
        @cache.read(cache_key(Rack::Session::SessionId.new(cookies[SessionKey]).private_id))
      )
    end
  end

  def test_can_read_session_with_legacy_id
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]

      sid = Rack::Session::SessionId.new(cookies[SessionKey])
      session = @cache.read(cache_key(sid.private_id))
      @cache.delete(cache_key(sid.private_id))
      @cache.write(cache_key(sid.public_id), session)

      get "/get_session_value"
      assert_response :success
      assert_equal 'foo: "bar"', response.body
    end
  end

  def test_session_read_by_legacy_id_is_saved_under_private_id
    with_test_route_set do
      get "/set_session_value"
      sid = Rack::Session::SessionId.new(cookies[SessionKey])
      @cache.write(cache_key(sid.public_id), @cache.read(cache_key(sid.private_id)))
      @cache.delete(cache_key(sid.private_id))

      get "/get_session_value"
      assert_equal({ "foo" => "bar" }, @cache.read(cache_key(sid.private_id)))
    end
  end

  def test_drop_session_in_the_legacy_id_as_well
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]

      sid = Rack::Session::SessionId.new(cookies[SessionKey])
      session = @cache.read(cache_key(sid.private_id))
      @cache.delete(cache_key(sid.private_id))
      @cache.write(cache_key(sid.public_id), session)

      get "/call_reset_session"
      assert_response :success
      assert_not_equal [], headers["Set-Cookie"]

      assert_nil @cache.read(cache_key(sid.private_id))
      assert_nil @cache.read(cache_key(sid.public_id))
    end
  end

  def test_doesnt_generate_same_sid_with_check_collisions
    cookie_options(check_collisions: true)

    expected_values = [
      +"eed45f3da20b5c4da3bc3b160f996315",
      +"eed45f3da20b5c4da3bc3b160f996315",
      +"eed45f3da20b5c4da3bc3b160f996316",
    ]
    counter = -1
    hex_generator = proc do
      counter += 1
      expected_values[counter]
    end

    SecureRandom.stub(:hex, hex_generator) do
      with_test_route_set do
        get "/set_session_value"
        assert_response :success
        assert cookies[SessionKey]

        first_sid = Rack::Session::SessionId.new(cookies[SessionKey])
        assert_equal expected_values[0], first_sid.public_id

        cookies.delete(SessionKey)

        get "/set_session_value"
        assert_response :success
        assert cookies[SessionKey]

        second_sid = Rack::Session::SessionId.new(cookies[SessionKey])
        assert_equal expected_values[2], second_sid.public_id
      end
    end
  end

  def test_cookie_only_false_reads_session_id_from_params
    cookie_options(cookie_only: false)

    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      session_id = cookies[SessionKey]

      reset!

      get "/get_session_value", params: { SessionKey => session_id }
      assert_response :success
      assert_equal 'foo: "bar"', response.body
    end
  end

  def test_same_site_in_subclass_default_options_wins_over_default
    store_class = Class.new(ActionDispatch::Session::CacheStore) do
      const_set(:DEFAULT_OPTIONS, superclass::DEFAULT_OPTIONS.merge(same_site: :strict).freeze)
    end
    @app = self.class.build_app do |middleware|
      middleware.use store_class, key: SessionKey, cache: ActiveSupport::Cache::MemoryStore.new
      middleware.delete ActionDispatch::ShowExceptions
    end

    with_test_route_set do
      get "/set_session_value"
      assert_set_cookie_attributes(SessionKey, "SameSite=Strict")
    end
  end

  def test_initialize_does_not_add_same_site_to_the_callers_options
    options = { cache: ActiveSupport::Cache::MemoryStore.new }
    ActionDispatch::Session::CacheStore.new(->(env) { [200, {}, []] }, options)

    assert_not options.key?(:same_site)
  end

  def test_delete_session_returns_nil_when_dropped
    cache = ActiveSupport::Cache::MemoryStore.new
    store = ActionDispatch::Session::CacheStore.new(->(env) { [200, {}, []] }, cache: cache)
    sid = Rack::Session::SessionId.new("0" * 32)

    # With options[:drop], delete_session must return nil so the session is
    # dropped rather than reassigned a fresh id (Rack's delete_session contract).
    assert_nil store.delete_session({}, sid, drop: true)

    # Without :drop, a fresh session id is returned.
    assert_not_nil store.delete_session({}, sid, {})
  end

  private
    def cache_key(id)
      "_session_id:#{id}"
    end

    def app
      @app ||= CacheStoreTest.app_under_test = self.class.build_app do |middleware|
        @cache ||= ActiveSupport::Cache::MemoryStore.new
        middleware.use @cache.middleware
        middleware.use ActionDispatch::Session::CacheStore, cookie_options.reverse_merge({ key: SessionKey, cache: @cache })
        middleware.delete ActionDispatch::ShowExceptions
      end
    end

    def with_test_route_set
      with_routing do |set|
        set.draw do
          ActionDispatch.deprecator.silence do
            get ":action", to: ::CacheStoreTest::TestController
          end
        end

        yield
      end
    end
end
