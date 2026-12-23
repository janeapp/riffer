# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Config::Future
  FLAGS = {
    openai_http_client: { default: true },
    openrouter_http_client: { default: true },
  }.freeze #: Hash[Symbol, { default: bool }]

  # @rbs @flags: Hash[Symbol, { default: bool }]
  # @rbs @enabled: Hash[Symbol, bool]

  #--
  # @rbs flags: Hash[Symbol, { default: bool }]
  # @rbs return: void
  def initialize(flags: FLAGS)
    @flags = flags
    @enabled = {}
    flags.each_key { |name| define_singleton_method(:"#{name}=") { |value| set(name, value) } }
  end

  #--
  # @rbs name: Symbol
  # @rbs return: bool
  def enabled?(name)
    flag(name)[:default] || @enabled.fetch(name, false)
  end

  private

  #--
  # @rbs name: Symbol
  # @rbs value: untyped
  # @rbs return: void
  def set(name, value)
    graduated = flag(name)[:default]
    enabled = Riffer::Helpers::Boolean.coerce(value, attribute: "config.future.#{name}")

    if graduated
      Riffer::Deprecation.warn(
        id: :"future_#{name}",
        message: "config.future.#{name} is now the default and setting it has no effect; remove it.",
      )
    end

    @enabled[name] = enabled
  end

  #--
  # @rbs name: Symbol
  # @rbs return: { default: bool }
  def flag(name)
    @flags.fetch(name) do
      known = @flags.empty? ? "none" : @flags.keys.map(&:inspect).join(", ")
      raise Riffer::ArgumentError, "unknown future flag #{name.inspect} (known flags: #{known})"
    end
  end
end
