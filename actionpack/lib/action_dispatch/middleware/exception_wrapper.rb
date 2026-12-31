# frozen_string_literal: true

require "active_support/core_ext/module/attribute_accessors"
require "active_support/syntax_error_proxy"
require "active_support/core_ext/thread/backtrace/location"
require "rack/utils"

module ActionDispatch
  class ExceptionWrapper
    singleton_class.attr_accessor :rescue_responses, :rescue_templates, :wrapper_exceptions, :silent_exceptions

    @rescue_responses = Hash.new(:internal_server_error).merge!(
      "ActionController::RoutingError"                     => :not_found,
      "AbstractController::ActionNotFound"                 => :not_found,
      "ActionController::MethodNotAllowed"                 => :method_not_allowed,
      "ActionController::UnknownHttpMethod"                => :method_not_allowed,
      "ActionController::NotImplemented"                   => :not_implemented,
      "ActionController::UnknownFormat"                    => :not_acceptable,
      "ActionDispatch::Http::MimeNegotiation::InvalidType" => :not_acceptable,
      "ActionController::MissingExactTemplate"             => :not_acceptable,
      "ActionController::InvalidAuthenticityToken"         => ActionDispatch::Constants::UNPROCESSABLE_CONTENT,
      "ActionController::InvalidCrossOriginRequest"        => ActionDispatch::Constants::UNPROCESSABLE_CONTENT,
      "ActionDispatch::Http::Parameters::ParseError"       => :bad_request,
      "ActionDispatch::RemoteIp::IpSpoofAttackError"       => :bad_request,
      "ActionController::BadRequest"                       => :bad_request,
      "ActionController::ParameterMissing"                 => :bad_request,
      "ActionController::TooManyRequests"                  => :too_many_requests,
      "Rack::QueryParser::ParameterTypeError"              => :bad_request,
      "Rack::QueryParser::InvalidParameterError"           => :bad_request,
      "ActiveSupport::Deadline::Exceeded"                  => :service_unavailable,
    ).freeze

    @rescue_templates = Hash.new("diagnostics").merge!(
      "ActionView::MissingTemplate"            => "missing_template",
      "ActionController::RoutingError"         => "routing_error",
      "AbstractController::ActionNotFound"     => "unknown_action",
      "ActiveRecord::StatementInvalid"         => "invalid_statement",
      "ActionView::Template::Error"            => "template_error",
      "ActionController::MissingExactTemplate" => "missing_exact_template",
    ).freeze

    @wrapper_exceptions = [
      "ActionView::Template::Error"
    ].freeze

    @silent_exceptions = [
      "ActionController::RoutingError",
      "ActionDispatch::Http::MimeNegotiation::InvalidType"
    ].freeze

    attr_reader :backtrace_cleaner, :wrapped_causes, :exception_class_name, :exception

    #: (ActiveSupport::BacktraceCleaner?, Exception | ActiveSupport::SyntaxErrorProxy) -> void
    def initialize(backtrace_cleaner, exception)
      @outer_exception = nil
      @backtrace_cleaner = backtrace_cleaner
      @exception_class_name = exception.class.name
      @wrapped_causes = wrapped_causes_for(exception, backtrace_cleaner)
      @exception = exception
      if exception.is_a?(SyntaxError)
        @exception = ActiveSupport::SyntaxErrorProxy.new(exception)
      end
      @backtrace = nil
    end

    #: () -> bool
    def routing_error?
      @exception.is_a?(ActionController::RoutingError)
    end

    #: () -> bool
    def template_error?
      @exception.is_a?(ActionView::Template::Error)
    end

    def sub_template_message
      @exception.sub_template_message
    end

    def has_cause?
      @exception.cause
    end

    def failures
      @exception.failures
    end

    #: () -> bool
    def has_corrections?
      @exception.respond_to?(:original_message) && @exception.respond_to?(:corrections)
    end

    def original_message
      @exception.original_message
    end

    def corrections
      @exception.corrections
    end

    def file_name
      @exception.file_name
    end

    def line_number
      @exception.line_number
    end

    def actions
      ActiveSupport::ActionableError.actions(@exception)
    end

    def unwrapped_exception
      exception = self.class.wrapper_exceptions.include?(@exception_class_name) ? @exception.cause : @exception
      ActiveSupport::SyntaxErrorProxy === exception ? exception.__getobj__ : exception
    end

    def annotated_source_code
      if exception.respond_to?(:annotated_source_code)
        exception.annotated_source_code
      else
        []
      end
    end

    def rescue_template
      self.class.rescue_templates[@exception_class_name]
    end

    def status_code
      self.class.status_code_for_exception(unwrapped_exception.class.name)
    end

    def exception_trace
      trace = application_trace
      trace = framework_trace if trace.empty? && !self.class.silent_exceptions.include?(@exception_class_name)
      trace
    end

    def application_trace
      clean_backtrace(:silent)
    end

    def framework_trace
      clean_backtrace(:noise)
    end

    def full_trace
      clean_backtrace(:all)
    end

    def traces
      application_trace_with_ids = []
      framework_trace_with_ids = []
      full_trace_with_ids = []
      application_traces = application_trace.map(&:to_s)

      full_trace = backtrace_cleaner&.clean_locations(backtrace, :all).presence || backtrace
      full_trace.each_with_index do |trace, idx|
        filtered_trace = backtrace_cleaner&.clean_frame(trace, :all) || trace

        trace_with_id = {
          exception_object_id: @exception.object_id,
          id: idx,
          trace: trace,
          filtered_trace: filtered_trace,
        }

        if application_traces.include?(filtered_trace.to_s)
          application_trace_with_ids << trace_with_id
        else
          framework_trace_with_ids << trace_with_id
        end

        full_trace_with_ids << trace_with_id
      end

      {
        "Application Trace" => application_trace_with_ids,
        "Framework Trace" => framework_trace_with_ids,
        "Full Trace" => full_trace_with_ids
      }
    end

    def self.status_code_for_exception(class_name)
      ActionDispatch::Response.rack_status_code(rescue_responses[class_name])
    end

    #: (ActionDispatch::Request) -> bool
    def show?(request)
      # We're treating `nil` as "unset", and we want the default setting to be `:all`.
      # This logic should be extracted to `env_config` and calculated once.
      config = request.get_header("action_dispatch.show_exceptions")

      case config
      when :none
        false
      when :rescuable
        rescue_response?
      else
        true
      end
    end

    #: () -> bool
    def rescue_response?
      self.class.rescue_responses.key?(@exception_class_name)
    end

    def source_extracts
      backtrace.map do |trace|
        extract_source(trace).merge(trace: trace)
      end
    end

    def trace_to_show
      if traces["Application Trace"].empty? && rescue_template != "routing_error"
        "Full Trace"
      else
        "Application Trace"
      end
    end

    def source_to_show_id
      (traces[trace_to_show].first || {})[:id]
    end

    def exception_name
      exception.cause.class.to_s
    end

    def message
      exception.message
    end

    def exception_inspect
      exception.inspect
    end

    def exception_id
      exception.object_id
    end

    protected
      # The exception this wrapper's exception is a cause of, whose
      # Template::Error, if any, knows the templates of this backtrace.
      attr_writer :outer_exception

    private
      class SourceMapLocation < ActiveSupport::Delegation::DelegateClass(Thread::Backtrace::Location) # :nodoc:
        def initialize(location, template)
          super(location)
          @template = template
        end

        def spot(exc)
          if defined?(::RubyVM::AbstractSyntaxTree) && RubyVM::AbstractSyntaxTree.respond_to?(:node_id_for_backtrace_location) && __getobj__.is_a?(Thread::Backtrace::Location)
            location = @template.spot(__getobj__)
          else
            location = super
          end

          if location
            @template.translate_location(__getobj__, location)
          end
        end
      end

      def backtrace
        @backtrace ||= build_backtrace
      end

      def build_backtrace
        locations = @exception.backtrace_locations || []
        built_methods = built_methods_for(locations)

        locations.map do |loc|
          if built_methods.key?(loc.base_label)
            thread_backtrace_location = if loc.respond_to?(:__getobj__)
              loc.__getobj__
            else
              loc
            end
            SourceMapLocation.new(thread_backtrace_location, built_methods[loc.base_label])
          else
            loc
          end
        end
      end

      # Maps the compiled template methods that can appear in +locations+ to
      # their templates.
      def built_methods_for(locations)
        built_methods = {}

        # A template rescues what it raises and rethrows it as a
        # Template::Error, which records each template it goes through. Those
        # are the templates whose methods are in the backtrace.
        outermost = @outer_exception || @exception
        [outermost, *causes_for(outermost)].each do |exception|
          next unless exception.is_a?(ActionView::Template::Error)

          exception.templates.each do |template|
            built_methods[template.method_name] = template if template.respond_to?(:method_name)
          end
        end

        # Otherwise collect the templates of every resolver, which is costly,
        # so only when a template method is in the backtrace.
        if locations.any? { |loc| !built_methods.key?(loc.base_label) && ActionView::Template.method_name?(loc.base_label) }
          ActionView::PathRegistry.all_resolvers.each do |resolver|
            resolver.built_templates.each do |template|
              built_methods[template.method_name] = template
            end
          end
        end

        built_methods
      end

      def causes_for(exception)
        return enum_for(__method__, exception) unless block_given?

        yield exception while exception = exception.cause
      end

      def wrapped_causes_for(exception, backtrace_cleaner)
        causes_for(exception).map do |cause|
          wrapper = self.class.new(backtrace_cleaner, cause)
          wrapper.outer_exception = exception
          wrapper
        end
      end

      def clean_backtrace(*args)
        if backtrace_cleaner
          backtrace_cleaner.clean(backtrace, *args)
        else
          backtrace
        end
      end

      def extract_source(trace)
        spot = trace.spot(@exception)

        if spot
          line = spot[:first_lineno]
          code = extract_source_fragment_lines(spot[:script_lines], line)

          if line == spot[:last_lineno]
            code[line] = [
              code[line][0, spot[:first_column]],
              code[line][spot[:first_column]...spot[:last_column]],
              code[line][spot[:last_column]..-1],
            ]
          end

          return {
            code: code,
            line_number: line
          }
        end

        file, line_number = extract_file_and_line_number(trace)

        {
          code: source_fragment(file, line_number),
          line_number: line_number
        }
      end

      def extract_source_fragment_lines(source_lines, line)
        start = [line - 3, 0].max
        lines = source_lines.drop(start).take(6)
        Hash[*(start + 1..(lines.count + start)).zip(lines).flatten]
      end

      def source_fragment(path, line)
        return unless Rails.respond_to?(:root) && Rails.root
        full_path = Rails.root.join(path)
        if File.file?(full_path)
          File.open(full_path, "r") do |file|
            extract_source_fragment_lines(file.each_line, line)
          end
        end
      end

      def extract_file_and_line_number(trace)
        [trace.path, trace.lineno]
      end
  end
end
