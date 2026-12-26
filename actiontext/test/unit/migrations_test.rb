# frozen_string_literal: true

require "test_helper"
require_relative "../../db/migrate/20180528164100_create_action_text_tables"

class ActionText::MigrationsTest < ActiveSupport::TestCase
  setup do
    @original_verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false

    @connection = ActiveRecord::Base.lease_connection
    @original_options = Rails.configuration.generators.options.deep_dup
  end

  teardown do
    Rails.configuration.generators.options = @original_options
    rerun_migration
    ActiveRecord::Migration.verbose = @original_verbose
  end

  test "migration creates a bigint record_id when the primary key type is bigserial" do
    Rails.configuration.generators do |g|
      g.orm :active_record, primary_key_type: :bigserial
    end

    rerun_migration

    columns = @connection.columns(ActionText::RichText.table_name).index_by(&:name)
    assert_equal "bigserial", columns["id"].sql_type
    assert_equal "bigint", columns["record_id"].sql_type
  end

  private
    def rerun_migration
      CreateActionTextTables.migrate(:down)
      CreateActionTextTables.migrate(:up)
    end
end
