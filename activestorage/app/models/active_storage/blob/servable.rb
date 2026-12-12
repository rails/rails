# frozen_string_literal: true

module ActiveStorage::Blob::Servable # :nodoc:
  def content_type_for_serving
    forcibly_serve_as_binary? ? ActiveStorage.binary_content_type : content_type
  end

  def forced_disposition_for_serving
    if forcibly_serve_as_binary? || !allowed_inline?
      :attachment
    end
  end

  private
    def forcibly_serve_as_binary?
      content_type_values.any? { |type| ActiveStorage.content_types_to_serve_as_binary.include?(type) }
    end

    def allowed_inline?
      type = inline_content_type
      !!type && ActiveStorage.content_types_allowed_inline.include?(type)
    end

    def content_type_values
      content_type.to_s.split(/[,\r\n]/).filter_map do |value|
        value.split(";", 2).first&.strip&.downcase.presence
      end
    end

    def inline_content_type
      match = /\A([^\s,;]+)[ \t]*(?:;[^,[:cntrl:]]*)?\z/.match(content_type.to_s)
      match[1].downcase if match
    end
end
