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
    # steep:ignore:start
    define_method(hook) do |*arguments, request: @current_request, **options|
      # An old hook can pass its last hash to +super+ without braces.
      arguments << options unless options.empty?
      request = arguments.first if arguments.first.is_a?(Riffer::Providers::Request)
      next super(*arguments) unless request

      @current_request = request
      next super(*arguments, request: request) unless hook == :build_request_params
      next super(request) if arguments.one?

      messages, model, options = arguments
      super(request.with(messages: messages, model: model, options: options))
    end
    # steep:ignore:end
  end
end
