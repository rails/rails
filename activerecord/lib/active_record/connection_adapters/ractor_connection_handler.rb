# frozen_string_literal: true

module ActiveRecord
  module ConnectionAdapters
    # Worker-Ractor stand-in for ConnectionHandler
    class RactorConnectionHandler # :nodoc:
      autoload :Dispatcher, "active_record/connection_adapters/ractor_connection_handler/dispatcher"
      autoload :Proxy, "active_record/connection_adapters/ractor_connection_handler/proxy"
      autoload :ProxyConnectionPool, "active_record/connection_adapters/ractor_connection_handler/proxy_connection_pool"
      autoload :AbstractProxyAdapter, "active_record/connection_adapters/ractor_connection_handler/abstract_proxy_adapter"
      autoload :MysqlProxyAdapter, "active_record/connection_adapters/ractor_connection_handler/mysql_proxy_adapter"
      autoload :PostgreSQLProxyAdapter, "active_record/connection_adapters/ractor_connection_handler/postgresql_proxy_adapter"
      autoload :SQLite3ProxyAdapter, "active_record/connection_adapters/ractor_connection_handler/sqlite3_proxy_adapter"

      include Proxy

      def self.instance
        ActiveSupport::Ractors[:active_record_ractor_connection_handler_instance] ||= new
      end

      # Blocks handed to main_operation may only capture single-assignment locals
      def connection_pool_list(role = nil)
        connection_role = role
        pool_specs = main_operation do
          specs = main_connection_handler.connection_pool_list(connection_role).map { |pool| pool.pool_config.pool_spec }
          ActiveSupport::Ractors.make_shareable(specs, copy: false)
        end
        pool_specs.map { |pool_spec| ProxyConnectionPool.for_spec(pool_spec) }
      end
      alias :connection_pools :connection_pool_list

      def connection_pool_names
        connection_pool_list.map { |pool| pool.connection_descriptor.name }.uniq
      end

      def each_connection_pool(role = nil, &block)
        return enum_for(__method__, role) unless block_given?

        connection_pool_list(role).each(&block)
      end

      def retrieve_connection(connection_name, role: ActiveRecord::Base.current_role, shard: ActiveRecord::Base.current_shard)
        retrieve_connection_pool(connection_name, role: role, shard: shard, strict: true).lease_connection
      end

      def retrieve_connection_pool(connection_name, role: ActiveRecord::Base.current_role, shard: ActiveRecord::Base.current_shard, strict: false)
        shareable_connection_name = ActiveSupport::Ractors.make_shareable(connection_name.to_s)
        connection_role = role
        connection_shard = shard
        strict_lookup = strict

        pool_spec = main_operation do
          pool = main_connection_handler.retrieve_connection_pool(
            shareable_connection_name,
            role: connection_role,
            shard: connection_shard,
            strict: strict_lookup,
          )
          pool && pool.pool_config.pool_spec
        end
        pool_spec && ProxyConnectionPool.for_spec(pool_spec)
      end

      def connected?(connection_name, role: ActiveRecord::Base.current_role, shard: ActiveRecord::Base.current_shard)
        pool = retrieve_connection_pool(connection_name, role: role, shard: shard)
        pool && pool.connected?
      end

      def active_connections?(role = nil)
        role = nil if role == :all
        ConnectionPool.each_used_pool do |pool|
          return true if manages?(pool, role) && pool.active_connection?
        end
        false
      end

      def clear_active_connections!(role = nil)
        role = nil if role == :all
        ConnectionPool.each_used_pool do |pool|
          next unless manages?(pool, role)

          pool.release_connection
          pool.reset_query_cache!
        end
      end

      def clear_reloadable_connections!(role = nil)
        clear_active_connections!(role)
      end

      def clear_all_connections!(role = nil)
        each_connection_pool(role).each(&:disconnect!)
      end

      def flush_idle_connections!(role = nil)
        each_connection_pool(role).each(&:flush!)
      end

      def establish_connection(config, owner_name: Base, role: Base.current_role, shard: Base.current_shard, clobber: false)
        connection_owner_name = owner_name
        config.validate! if config.is_a?(DatabaseConfigurations::DatabaseConfig)
        db_config = ActiveSupport::Ractors.make_shareable(config)
        connection_role = role
        connection_shard = shard
        clobber_existing = clobber

        pool_spec = main_operation do
          pool = main_connection_handler.establish_connection(
            db_config.dup,
            owner_name: connection_owner_name,
            role: connection_role,
            shard: connection_shard,
            clobber: clobber_existing,
          )
          pool.pool_config.pool_spec
        end

        ProxyConnectionPool.for_spec(pool_spec)
      end

      def remove_connection_pool(connection_name, role: ActiveRecord::Base.current_role, shard: ActiveRecord::Base.current_shard)
        shareable_connection_name = ActiveSupport::Ractors.make_shareable(connection_name.to_s)
        connection_role = role
        connection_shard = shard

        main_operation do
          main_connection_handler.remove_connection_pool(
            shareable_connection_name, role: connection_role, shard: connection_shard
          )
        end
      end

      def main_ractor_handler
        Proxy.main_connection_handler
      end

      private
        def manages?(pool, role)
          pool.is_a?(ProxyConnectionPool) && (role.nil? || pool.role == role)
        end
    end
  end
end
