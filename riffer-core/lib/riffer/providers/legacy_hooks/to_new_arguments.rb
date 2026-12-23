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
    define_method(hook) do |*arguments, request: @current_request, **keywords, &block|
      arguments, keywords = Riffer::Providers::LegacyHooks.restore_last_hash(hook, arguments, keywords)
      request = arguments.first if arguments.first.is_a?(Riffer::Providers::Request)
      next super(*arguments, **keywords, &block) unless request

      @current_request = request
      next super(*arguments, request: request, **keywords, &block) unless hook == :build_request_params
      next super(*arguments, **keywords, &block) if arguments.first.equal?(request)

      messages, model, options, *extra = arguments
      super(request.with(messages: messages, model: model, options: options), *extra, **keywords, &block)
    end
    # steep:ignore:end
  end
end
