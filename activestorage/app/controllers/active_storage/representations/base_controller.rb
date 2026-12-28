# frozen_string_literal: true

class ActiveStorage::Representations::BaseController < ActiveStorage::BaseController # :nodoc:
  include ActiveStorage::SetBlob

  before_action :set_representation

  private
    def blob_scope
      ActiveStorage::Blob.scope_for_strict_loading
    end

    def set_representation
      @representation = @blob.representation(params[:variation_key])
    rescue ActiveSupport::MessageVerifier::InvalidSignature
      head :not_found
    end

    # Process here instead of in a before_action, so that any before_action can halt
    # the request before the blob is downloaded, and actions defined by subclasses
    # still get a processed representation.
    def send_action(...)
      # Applications can override set_representation without assigning @representation.
      @representation&.processed
    rescue ActiveStorage::FileNotFoundError
      no_store
      head :not_found
    else
      super
    end
end
