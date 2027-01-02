# frozen_string_literal: true

module ActionText
  # # Action Text Attachable
  #
  # Include this module to make a record attachable to an ActionText::Content.
  #
  #     class Person < ApplicationRecord
  #       include ActionText::Attachable
  #     end
  #
  #     person = Person.create! name: "Javan"
  #     html = %Q(<action-text-attachment sgid="#{person.attachable_sgid}"></action-text-attachment>)
  #     content = ActionText::Content.new(html)
  #     content.attachables # => [person]
  module Attachable
    extend ActiveSupport::Concern

    LOCATOR_NAME = "attachable"

    class << self
      # Extracts the `ActionText::Attachable` from the attachment HTML node:
      #
      #     person = Person.create! name: "Javan"
      #     html = %Q(<action-text-attachment sgid="#{person.attachable_sgid}"></action-text-attachment>)
      #     fragment = ActionText::Fragment.wrap(html)
      #     attachment_node = fragment.find_all(ActionText::Attachment.tag_name).first
      #     ActionText::Attachable.from_node(attachment_node) # => person
      #
      #: (Nokogiri::XML::Element) -> (ActionText::Attachable | GlobalID::Identification | ActionText::Attachables::ContentAttachment | ActionText::Attachables::RemoteImage | ActionText::Attachables::MissingAttachable)
      def from_node(node)
        if attachable = located_attachable(node) || attachable_from_sgid(node["sgid"])
          attachable
        elsif attachable = ActionText::Attachables::ContentAttachment.from_node(node)
          attachable
        elsif attachable = ActionText::Attachables::RemoteImage.from_node(node)
          attachable
        else
          ActionText::Attachables::MissingAttachable.new(node["sgid"])
        end
      end

      def from_attachable_sgid(sgid, options = {})
        method = sgid.is_a?(Array) ? :locate_many_signed : :locate_signed
        record = GlobalID::Locator.public_send(method, sgid, options.merge(for: LOCATOR_NAME))
        record || raise(ActiveRecord::RecordNotFound)
      end

      # Locates multiple attachables in bulk, one query per model class, and
      # returns them as a hash keyed by SGID. SGIDs that cannot be parsed or
      # located are omitted:
      #
      #     attachable = Person.create! name: "Javan"
      #     sgid = attachable.attachable_sgid
      #     ActionText::Attachable.from_attachable_sgids([sgid, "missing"])
      #     # => { sgid => person }
      def from_attachable_sgids(sgids) # :nodoc:
        gids_by_sgid = Array(sgids).uniq.each_with_object({}) do |sgid, hash|
          if gid = SignedGlobalID.parse(sgid, for: LOCATOR_NAME)
            hash[sgid] = gid
          end
        end

        attachables_by_sgid = {}

        # +locate_many+ sends every GID to the locator of the first, so GIDs
        # are grouped by locator. It returns the located records in the order
        # of its GIDs, omitting any it couldn't find or returning +nil+ for
        # them, so GIDs and records are walked in lockstep, advancing the
        # record pointer past +nil+ entries and matches.
        gids_by_sgid.group_by { |_sgid, gid| GlobalID::Locator.locator_for(gid) }.each_value do |pairs|
          records = GlobalID::Locator.locate_many(pairs.map(&:last), ignore_missing: true)

          index = 0
          pairs.each do |sgid, gid|
            break if index >= records.size

            record = records[index]
            if record.nil?
              index += 1
            elsif matches_gid?(record, gid)
              attachables_by_sgid[sgid] = record
              index += 1
            end
          end
        end

        attachables_by_sgid
      end

      # Runs the block with +from_node+ using +attachable+, the record the bulk
      # lookup located, for +node+ while it carries the same SGID. +from_node+
      # looks up the SGID itself only when there is none. This is how a record
      # located in bulk reaches +from_node+, so that an application's override
      # of it sees every attachable.
      def with_located_attachable(node, attachable) # :nodoc:
        previous = ActiveSupport::IsolatedExecutionState[:action_text_located_attachable]
        ActiveSupport::IsolatedExecutionState[:action_text_located_attachable] = [ node, node["sgid"], attachable ]
        yield
      ensure
        ActiveSupport::IsolatedExecutionState[:action_text_located_attachable] = previous
      end

      private
        def attachable_from_sgid(sgid)
          from_attachable_sgid(sgid)
        rescue ActiveRecord::RecordNotFound
          nil
        end

        def located_attachable(node)
          located_node, located_sgid, attachable = ActiveSupport::IsolatedExecutionState[:action_text_located_attachable]
          attachable if node.equal?(located_node) && node["sgid"] == located_sgid
        end

        def matches_gid?(record, gid)
          record_id = record.id.is_a?(Array) ? record.id.map(&:to_s) : record.id.to_s
          gid.model_id == record_id && record.class <= gid.model_class
        end
    end

    class_methods do
      def from_attachable_sgid(sgid)
        ActionText::Attachable.from_attachable_sgid(sgid, only: self)
      end

      # Returns the path to the partial that is used for rendering missing
      # attachables. Defaults to "action_text/attachables/missing_attachable".
      #
      # Override to render a different partial:
      #
      #     class User < ApplicationRecord
      #       def self.to_missing_attachable_partial_path
      #         "users/missing_attachable"
      #       end
      #     end
      #
      #: () -> String
      def to_missing_attachable_partial_path
        ActionText::Attachables::MissingAttachable::DEFAULT_PARTIAL_PATH
      end
    end

    # Returns the Signed Global ID for the attachable. The purpose of the ID is set
    # to 'attachable' so it can't be reused for other purposes.
    #
    #: () -> String
    def attachable_sgid
      to_sgid(expires_in: nil, for: LOCATOR_NAME).to_s
    end

    def attachable_content_type
      try(:content_type) || "application/octet-stream"
    end

    def attachable_filename
      filename.to_s if respond_to?(:filename)
    end

    def attachable_filesize
      try(:byte_size) || try(:filesize)
    end

    def attachable_metadata
      try(:metadata) || {}
    end

    #: () -> bool
    def previewable_attachable?
      false
    end

    # Returns the path to the partial that is used for rendering the attachable in
    # Trix. Defaults to `to_partial_path`.
    #
    # Override to render a different partial:
    #
    #     class User < ApplicationRecord
    #       def to_trix_content_attachment_partial_path
    #         "users/trix_content_attachment"
    #       end
    #     end
    def to_trix_content_attachment_partial_path
      to_editor_content_attachment_partial_path
    end
    deprecate to_trix_content_attachment_partial_path: :to_editor_content_attachment_partial_path, deprecator: ActionText.deprecator

    # Returns the path to the partial that is used for rendering the attachable in
    # the rich text editor. Defaults to `to_partial_path`.
    #
    # Override to render a different partial:
    #
    #     class User < ApplicationRecord
    #       def to_editor_content_attachment_partial_path
    #         "users/editor_content_attachment"
    #       end
    #     end
    #
    #: () -> String
    def to_editor_content_attachment_partial_path
      to_partial_path
    end

    # Returns the path to the partial that is used for rendering the attachable.
    # Defaults to `to_partial_path`.
    #
    # Override to render a different partial:
    #
    #     class User < ApplicationRecord
    #       def to_attachable_partial_path
    #         "users/attachable"
    #       end
    #     end
    #
    #: () -> String
    def to_attachable_partial_path
      to_partial_path
    end

    def to_rich_text_attributes(attributes = {})
      attributes.dup.tap do |attrs|
        attrs[:sgid] = attachable_sgid
        attrs[:content_type] = attachable_content_type
        attrs[:previewable] = true if previewable_attachable?
        attrs[:filename] = attachable_filename
        attrs[:filesize] = attachable_filesize
        attrs[:width] = attachable_metadata[:width]
        attrs[:height] = attachable_metadata[:height]
      end.compact
    end

    # See ActiveModel::Serialization#read_attribute_for_serialization.
    #
    #: (String | Symbol) -> top
    def read_attribute_for_serialization(key)
      if key == "attachable_sgid"
        persisted? ? super : nil
      else
        super
      end
    end

    private
      def attribute_names_for_serialization
        super + ["attachable_sgid"]
      end
  end
end
