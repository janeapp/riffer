# frozen_string_literal: true
# rbs_inline: enabled

# <tt>::OpenTelemetry</tt> constants must appear only inside method bodies, so
# the gem eager-loads cleanly when the OpenTelemetry API is absent.
class Riffer::Tracing::Otel
  SUPPORTED_API_VERSIONS = Gem::Requirement.new(">= 1.1", "< 2") #: Gem::Requirement

  # Keeps callers from touching <tt>::OpenTelemetry</tt> constants (status
  # objects in particular).
  class Span
    # @rbs @otel_span: untyped

    # @rbs otel_span: untyped
    # @rbs return: void
    def initialize(otel_span)
      @otel_span = otel_span
    end

    # @rbs key: String
    # @rbs value: untyped
    # @rbs return: void
    def set_attribute(key, value)
      @otel_span.set_attribute(key, value)
    end

    # @rbs name: String
    # @rbs attributes: Hash[String, untyped]?
    # @rbs return: void
    def add_event(name, attributes: nil)
      @otel_span.add_event(name, attributes: attributes)
    end

    # @rbs exception: Exception
    # @rbs return: void
    def record_exception(exception)
      @otel_span.record_exception(exception)
    end

    # @rbs description: String
    # @rbs return: void
    def error!(description = "")
      @otel_span.status = ::OpenTelemetry::Trace::Status.error(description)
    end

    # @rbs return: bool
    def recording?
      @otel_span.recording?
    end
  end

  class << self
    # Returns +nil+ so resolution falls back to NoOp.
    #
    # @rbs provider: untyped
    # @rbs return: Riffer::Tracing::Otel?
    def build(provider: nil)
      version = api_version
      return nil unless version

      unless supported?(version)
        Kernel.warn "riffer: opentelemetry-api #{version} is outside the supported range " \
                    "(#{SUPPORTED_API_VERSIONS}); tracing is disabled"
        return nil
      end

      new(provider: provider || ::OpenTelemetry.tracer_provider)
    end

    # @rbs return: bool
    def available?
      version = api_version
      return false unless version

      supported?(version)
    end

    # opentelemetry-api is undeclared, so this is the only protection against
    # an incompatible API.
    #
    # @rbs version: Gem::Version
    # @rbs return: bool
    def supported?(version)
      SUPPORTED_API_VERSIONS.satisfied_by?(version)
    end

    private

    # @rbs return: Gem::Version?
    def api_version
      require "opentelemetry"
      spec = Gem.loaded_specs["opentelemetry-api"] #: untyped
      spec&.version
    rescue ::LoadError
      nil
    end
  end

  # @rbs @tracer: untyped

  # @rbs provider: untyped
  # @rbs return: void
  def initialize(provider:)
    @tracer = provider.tracer("riffer", Riffer::VERSION)
  end

  # @rbs [R] (String name, attributes: Hash[String, untyped]?, kind: Symbol) { (Riffer::Tracing::Otel::Span) -> R } -> R
  def in_span(name, attributes:, kind:)
    @tracer.in_span(name, attributes: attributes, kind: kind) do |otel_span, _context|
      yield Span.new(otel_span)
    end
  end

  # @rbs return: untyped
  def current_context
    ::OpenTelemetry::Context.current
  end

  # @rbs [R] (untyped context) { () -> R } -> R
  def with_context(context)
    return yield if context.nil?

    # with_current yields the context, so Steep rejects forwarding a block that takes none.
    ::OpenTelemetry::Context.with_current(context) { yield } # rubocop:disable Style/ExplicitBlockArgument
  end
end
