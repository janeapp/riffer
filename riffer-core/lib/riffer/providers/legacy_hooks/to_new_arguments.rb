# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::LegacyHooks::ToNewArguments < Module
  # @rbs hooks: Array[Symbol]
  # @rbs public_hooks: Array[Symbol]
  # @rbs return: void
  def initialize(hooks, public_hooks: [])
    super()
    hooks.each { |hook| define_hook(hook) }
    (hooks - public_hooks).each { |hook| private(hook) }
  end

  private

  # @rbs hook: Symbol
  # @rbs return: void
  def define_hook(hook)
    old_count = Riffer::Providers::LegacyHooks::OLD_ARGUMENT_COUNTS.fetch(hook)

    # steep:ignore:start
    define_method(hook) do |*arguments|
      @current_request = arguments.last if arguments.last.is_a?(Riffer::Providers::Request)
      next super(*arguments) unless @current_request && arguments.size == old_count
      next super(*arguments, @current_request) unless hook == :build_request_params

      messages, model, options = arguments
      super(@current_request.with(messages: messages, model: model, options: options))
    end
    # steep:ignore:end
  end
end
