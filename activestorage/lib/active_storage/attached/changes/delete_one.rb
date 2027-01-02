# frozen_string_literal: true

module ActiveStorage
  class Attached::Changes::DeleteOne # :nodoc:
    attr_reader :name
    attr_accessor :record

    def initialize(name, record)
      @name, @record = name, record
    end

    def attachment
      nil
    end

    def analyze
      # Nothing to analyze when deleting
    end

    def save
      record.public_send("#{name}_attachment=", nil)
      @saved = true
    end

    def saved?
      @saved
    end
  end
end
