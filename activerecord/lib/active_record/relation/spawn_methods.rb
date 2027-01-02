# frozen_string_literal: true

require "active_support/core_ext/hash/except"
require "active_support/core_ext/hash/slice"
require "active_record/relation/merger"

module ActiveRecord
  module SpawnMethods
    def spawn # :nodoc:
      already_in_scope?(model.scope_registry) ? model.all : clone
    end

    # Merges in the conditions from `other`, if `other` is an ActiveRecord::Relation.
    # Returns an array representing the intersection of the resulting records with `other`, if `other` is an array.
    #
    # ```
    # Post.where(published: true).joins(:comments).merge( Comment.where(spam: false) )
    # # Performs a single join query with both where conditions.
    #
    # recent_posts = Post.order(created_at: :desc).first(5)
    # Post.where(published: true).merge(recent_posts)
    # # Returns the intersection of all published posts with the 5 most recently created posts.
    # # (This is just an example. You'd probably want to do this with a single query!)
    # ```
    #
    # Procs will be evaluated by merge:
    #
    # ```
    # Post.where(published: true).merge(-> { joins(:comments) })
    # # => Post.where(published: true).joins(:comments)
    # ```
    #
    # This is mainly intended for sharing common conditions between multiple associations.
    #
    # For conditions that exist in both relations, those from `other` will take precedence.
    # To find the intersection of two relations, use QueryMethods#and.
    #
    #: (ActiveRecord::Relation | Hash[Symbol, top]) -> ActiveRecord::Relation
    #: (Array[ActiveRecord::Base]) -> Array[ActiveRecord::Base]
    #: [R] (^() [self: ActiveRecord::Relation] -> R) -> R
    def merge(other)
      if other.is_a?(Array)
        records & other
      elsif other
        spawn.merge!(other)
      else
        raise ArgumentError, "invalid argument: #{other.inspect}."
      end
    end

    def merge!(other) # :nodoc:
      if other.is_a?(Hash)
        Relation::HashMerger.new(self, other).merge
      elsif other.is_a?(Relation)
        other.merge_into(self)
      elsif other.respond_to?(:to_proc)
        instance_exec(&other)
      else
        raise ArgumentError, "#{other.inspect} is not an ActiveRecord::Relation"
      end
    end

    def merge_into(relation) # :nodoc:
      Relation::Merger.new(relation, self).merge
    end

    # Removes the condition(s) specified in `skips` from the query.
    #
    # ```
    # Post.order(id: :asc).except(:order)                  # removes the order condition
    # Post.where('id > 10').order(id: :asc).except(:where) # removes the where condition but keeps the order
    # ```
    def except(*skips)
      skips |= [:with_recursive] if skips.include?(:with)
      relation_with @values.except(*skips)
    end

    # Keeps only the condition(s) specified in `onlies` in the query, removing all others.
    #
    # ```
    # Post.order(id: :asc).only(:where)         # keeps only the where condition, removes the order
    # Post.order(id: :asc).only(:where, :order) # keeps only the where and order conditions
    # ```
    def only(*onlies)
      onlies |= [:with_recursive] if onlies.include?(:with)
      relation_with @values.slice(*onlies)
    end

    private
      def relation_with(values)
        result = clone
        result.instance_variable_set(:@values, values)
        result
      end
  end
end
