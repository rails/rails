# frozen_string_literal: true

module ARTest
  QUOTED_TYPE = ActiveRecord::Base.lease_connection.quote_column_name("type")

  module GlobalConfig
    def self.apply
      Thread.abort_on_exception = true

      ActiveRecord.deprecator.behavior = :raise
      ActiveModel.deprecator.behavior = :raise

      ActiveRecord.permanent_connection_checkout = :disallowed
      ActiveRecord::Delegation::DelegateCache.delegate_base_methods = false
      ActiveRecord::Relation.remove_method(:klass)
      I18n.enforce_available_locales = false

      ActiveRecord::Base.automatically_invert_plural_associations = true
      ActiveRecord.belongs_to_required_validates_foreign_key = false
      ActiveRecord.association_scope_keeps_owner_conditions = true
      ActiveRecord.association_scope_keeps_sti_type_condition = true
      ActiveRecord.association_scope_keeps_source_type_condition = true
      ActiveRecord.enum_array_uses_column_type = true
    end
  end
end
