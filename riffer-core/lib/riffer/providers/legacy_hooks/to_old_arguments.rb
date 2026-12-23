# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::LegacyHooks::ToOldArguments < Module
  # @rbs @hooks: Array[UnboundMethod]

  attr_reader :owner #: Module # @dynamic owner

  # @rbs hooks: Array[UnboundMethod]
  # @rbs return: void
  def initialize(hooks)
    super()
    @hooks = hooks
  end

  # @rbs return: Array[String]
  def hook_names
    @hooks.map { |hook| "#{owner}##{hook.name}" }
  end

  private

  # @rbs owner: Module
  # @rbs return: void
  def included(owner)
    super
    @owner = owner
    @hooks.each { |hook| replace_hook(hook) }
  end

  # @rbs hook: UnboundMethod
  # @rbs return: void
  def replace_hook(hook)
    name = hook.name
    private_hook = owner.private_method_defined?(name, false)

    # steep:ignore:start
    # Replaced on the owner, since a module prepended here would run before the ones the owner already has.
    owner.remove_method(name)
    owner.define_method(name) do |*arguments, request: nil, **keywords, &block|
      arguments, keywords = Riffer::Providers::LegacyHooks.restore_last_hash(name, arguments, keywords)
      request = arguments.first if arguments.first.is_a?(Riffer::Providers::Request)
      next hook.bind_call(self, *arguments, **keywords, &block) unless request

      @current_request = request
      # Old hooks read these, so a provider that has one can't be shared between threads.
      @current_tools = decodable_tools(request)
      @current_model = request.model
      # Copies, since an old hook could change its options in place.
      if name == :build_request_params
        arguments = [request.messages.dup, request.model, request.options.dup, *arguments.drop(1)]
      end

      hook.bind_call(self, *arguments, **keywords, &block)
    end
    # steep:ignore:end
    owner.send(:private, name) if private_hook
  end
end
