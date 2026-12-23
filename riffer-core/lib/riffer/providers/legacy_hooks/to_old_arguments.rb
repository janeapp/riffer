# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::LegacyHooks::ToOldArguments < Module
  # @rbs @hooks: Array[UnboundMethod]

  attr_reader :owner #: Module # @dynamic owner

  # @rbs owner: Module
  # @rbs hooks: Array[UnboundMethod]
  # @rbs return: void
  def initialize(owner, hooks)
    super()
    @owner = owner
    @hooks = hooks
  end

  # @rbs return: Array[String]
  def hook_names
    @hooks.map { |hook| "#{owner}##{hook.name}" }
  end

  private

  # @rbs (Module _base) -> void
  def included(_base)
    super
    @hooks.each { |hook| replace_hook(hook) }
  end

  # @rbs hook: UnboundMethod
  # @rbs return: void
  def replace_hook(hook)
    name = hook.name
    old_count = Riffer::Providers::LegacyHooks::OLD_ARGUMENT_COUNTS.fetch(name)
    private_hook = owner.private_method_defined?(name, false)

    # steep:ignore:start
    # Replaced on the owner, since a module prepended here would run before the ones the owner already has.
    owner.remove_method(name)
    owner.define_method(name) do |*arguments|
      next hook.bind_call(self, *arguments) if arguments.size == old_count

      request = arguments.last
      @current_request = request
      # Old hooks read these, so a provider that has one can't be shared between threads.
      @current_tools = request.tools
      @current_model = request.model
      # Copies, since an old hook could change its options in place.
      arguments = [request.messages.dup, request.model, request.options.dup] if name == :build_request_params

      hook.bind_call(self, *arguments.first(old_count))
    end
    # steep:ignore:end
    owner.send(:private, name) if private_hook
  end
end
