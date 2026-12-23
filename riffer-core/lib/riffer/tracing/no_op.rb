# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Tracing::NoOp # :nodoc: all
  extend self

  class Span
    #--
    # @rbs key: String
    # @rbs value: untyped
    # @rbs return: void
    def set_attribute(key, value); end

    #--
    # @rbs name: String
    # @rbs attributes: Hash[String, untyped]?
    # @rbs return: void
    def add_event(name, attributes: nil); end

    #--
    # @rbs exception: Exception
    # @rbs return: void
    def record_exception(exception); end

    #--
    # @rbs description: String
    # @rbs return: void
    def error!(description = ""); end

    #--
    # @rbs return: bool
    def recording?
      false
    end
  end

  SPAN = Span.new.freeze #: Riffer::Tracing::NoOp::Span

  #--
  # @rbs [R] (String _name, **untyped) { (Riffer::Tracing::NoOp::Span) -> R } -> R
  def in_span(_name, **)
    yield SPAN
  end

  #--
  # @rbs return: nil
  def current_context
    nil
  end

  #--
  # @rbs [R] (untyped _context) { () -> R } -> R
  def with_context(_context)
    yield
  end
end
