# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Providers::LegacyHooks
  extend self

  # @rbs @mutex: Thread::Mutex

  OLD_ARGUMENT_COUNTS = {
    build_request_params: 3,
    execute_generate: 1,
    execute_stream: 2,
    extract_token_usage: 1,
    extract_finish_reason: 1,
    extract_provider_metadata: 2,
    extract_model: 1,
    extract_parts: 1,
    extract_reasoning: 1,
    extract_content: 1,
    extract_tool_calls: 1,
  }.freeze #: Hash[Symbol, Integer]

  @mutex = Mutex.new

  # @rbs provider: Riffer::Providers::Base
  # @rbs return: void
  def adapt(provider)
    # The singleton class, so a hook defined on one instance, as test suites do, is adapted too.
    adapters = @mutex.synchronize { adapt_ancestors(provider.singleton_class) }
    return if adapters.empty?

    Riffer::Deprecation.warn(
      id: :provider_hook_arguments,
      message: "#{adapters.flat_map(&:hook_names).join(', ')} without the request argument is deprecated and will " \
               "stop working; take the Riffer::Providers::Request as the last argument, or the only one of " \
               "build_request_params (see UPGRADING.md).",
    )
  end

  private

  # @rbs provider_class: Class
  # @rbs return: Array[Riffer::Providers::LegacyHooks::ToOldArguments]
  def adapt_ancestors(provider_class)
    owners = provider_class.ancestors.take_while { |ancestor| ancestor != Riffer::Providers::Base }
    owners.each { |owner| adapt_old_hooks(owner) }

    adapters = provider_class.ancestors.grep(ToOldArguments) #: Array[ToOldArguments]
    last_adapter = adapters.last
    # An old hook that calls another hook reaches these owners first, and theirs may already take the request.
    # Owners further back are behind the ToNewArguments that adapt_old_hooks includes.
    owners.take(owners.index(last_adapter.owner).to_i + 1).each { |owner| adapt_new_hooks(owner) } if last_adapter
    adapters
  end

  # @rbs owner: Module
  # @rbs return: void
  def adapt_old_hooks(owner)
    hooks = own_hooks(owner).select { |hook| old_arguments?(hook) }
    return if hooks.empty?

    owner.include(ToOldArguments.new(owner, hooks))
    # A new module each time: Ruby skips an include that a superclass already has.
    owner.include(ToNewArguments.new(OLD_ARGUMENT_COUNTS.keys))
    owner.include(Pricing)
  end

  # @rbs owner: Module
  # @rbs return: void
  def adapt_new_hooks(owner)
    # A hook behind a prepended module is reached through that module, which is adapted itself.
    hooks = own_hooks(owner).map(&:name).select { |name| owner.instance_method(name).owner == owner }
    return if hooks.empty?

    public_hooks = hooks.select { |name| owner.public_method_defined?(name, false) }
    owner.prepend(ToNewArguments.new(hooks, public_hooks: public_hooks))
  end

  # @rbs owner: Module
  # @rbs return: Array[UnboundMethod]
  def own_hooks(owner)
    return [] if owner.is_a?(ToNewArguments)

    OLD_ARGUMENT_COUNTS.keys.filter_map do |name|
      next unless owner.method_defined?(name, false) || owner.private_method_defined?(name, false)

      # @type var hook: UnboundMethod?
      hook = owner.instance_method(name)
      # A module prepended to the owner comes before the owner's own method.
      hook = hook.super_method while hook && hook.owner != owner
      hook
    end
  end

  # @rbs hook: UnboundMethod
  # @rbs return: bool
  def old_arguments?(hook)
    counts = hook.parameters.map(&:first).tally
    !counts.key?(:rest) && counts.fetch(:req, 0) + counts.fetch(:opt, 0) == OLD_ARGUMENT_COUNTS.fetch(hook.name)
  end
end
