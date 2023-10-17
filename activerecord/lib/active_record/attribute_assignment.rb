# frozen_string_literal: true

module ActiveRecord
  module AttributeAssignment
    private
      # Translate Active Model's errors so that callers can keep rescuing
      # Active Record's error classes (which inherit from ActiveRecordError).
      # This is done here rather than in `assign_attributes` because scoping
      # and associations call `_assign_attributes` directly.
      def _assign_attributes(attributes)
        super
      rescue ActiveModel::MultiparameterAssignmentErrors => error
        errors = error.errors.map do |assignment_error|
          ActiveRecord::AttributeAssignmentError.new(assignment_error.message, assignment_error.exception, assignment_error.attribute)
        end
        raise ActiveRecord::MultiparameterAssignmentErrors.new(errors), error.message
      end
  end
end
