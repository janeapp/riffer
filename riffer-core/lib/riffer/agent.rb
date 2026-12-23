# frozen_string_literal: true
# rbs_inline: enabled

require "json"

class Riffer::Agent
  extend Riffer::Registrable

  # @rbs self.@config: Riffer::Agent::Config?

  INTERRUPT_MAX_STEPS = :max_steps #: Symbol

  # @rbs return: Riffer::Agent::Config
  def self.config
    @config ||= Riffer::Agent::Config.new
  end

  # @rbs subclass: Class
  # @rbs return: void
  def self.inherited(subclass)
    super
    copy = config.dup
    # The identifier is identity, not inheritable config: two classes claiming
    # one raise Riffer::DuplicateIdentifierError at the next registry lookup.
    copy.identifier = nil
    subclass.instance_variable_set(:@config, copy)
  end
  private_class_method :inherited

  # @rbs value: String?
  # @rbs return: String
  def self.identifier(value = nil)
    value.nil? ? (config.identifier || Riffer::Helpers::Identifier.for(self)) : (config.identifier = value)
  end

  # @rbs value: (String | Proc)?
  # @rbs return: (String | Proc)?
  def self.model(value = nil)
    value.nil? ? config.model : (config.model = value)
  end

  # @rbs value: (Riffer::Providers::Base | Proc)?
  # @rbs return: (Riffer::Providers::Base | Proc)?
  def self.provider(value = nil)
    value.nil? ? config.provider : (config.provider = value)
  end

  # @rbs value: (String | Proc)?
  # @rbs return: (String | Proc)?
  def self.instructions(value = nil)
    value.nil? ? config.instructions : (config.instructions = value)
  end

  # @rbs options: Hash[Symbol, untyped]?
  # @rbs return: Hash[Symbol, untyped]
  def self.model_options(options = nil)
    options.nil? ? config.model_options : (config.model_options = options)
  end

  # @rbs params: Riffer::Params?
  # @rbs strategy: Symbol?
  # @rbs &block: ?(Riffer::Params) [self: Riffer::Params] -> void
  # @rbs return: Riffer::Params?
  def self.structured_output(params = nil, strategy: nil, &block)
    if block
      params = Riffer::Params.new
      params.instance_eval(&block)
    end
    config.structured_output = params if params
    config.structured_output_strategy = strategy if strategy
    config.structured_output
  end

  # @rbs *value: Numeric?
  # @rbs return: Numeric?
  def self.max_steps(*value)
    # The splat tells a bare read apart from +max_steps nil+ (unlimited).
    return config.max_steps if value.empty?

    config.max_steps = value.first
  end

  # @rbs value: (Symbol | String)?
  # @rbs return: Symbol?
  def self.reasoning(value = nil)
    config.reasoning = value if value
    config.reasoning
  end

  # @rbs value: (Array[singleton(Riffer::Tool)] | Proc)?
  # @rbs return: (Array[singleton(Riffer::Tool)] | Proc)?
  def self.uses_tools(value = nil)
    value.nil? ? config.tools_config : (config.tools_config = value)
  end

  # @rbs value: (Array[singleton(Riffer::Tool)] | Proc)?
  # @rbs strategy: Symbol?
  # @rbs return: (Array[singleton(Riffer::Tool)] | Proc)?
  def self.deferred_tools(value = nil, strategy: nil)
    config.deferred_tools_config = value if value
    config.deferred_tools_strategy = strategy if strategy
    config.deferred_tools_config
  end

  # @rbs value: (singleton(Riffer::Tools::Runtime) | Riffer::Tools::Runtime | Proc)?
  # @rbs return: singleton(Riffer::Tools::Runtime) | Riffer::Tools::Runtime | Proc
  def self.tool_runtime(value = nil)
    value.nil? ? config.tool_runtime : (config.tool_runtime = value)
  end

  # @rbs &block: ?(Riffer::Skills::Config) [self: Riffer::Skills::Config] -> void
  # @rbs return: Riffer::Skills::Config?
  def self.skills(&block)
    if block
      skills_config = Riffer::Skills::Config.new
      skills_config.instance_eval(&block)
      config.skills_config = skills_config
    end
    config.skills_config
  end

  # @rbs prompt: String?
  # @rbs files: Array[Hash[Symbol, untyped] | Riffer::Messages::User::FilePart]?
  # @rbs context: Hash[Symbol, untyped]?
  # @rbs tags: Hash[(String | Symbol), untyped]
  # @rbs return: Riffer::Agent::Response
  def self.generate(prompt = nil, files: nil, context: nil, tags: {})
    new(context: context).generate(prompt, files: files, tags: tags)
  end

  # @rbs prompt: String?
  # @rbs files: Array[Hash[Symbol, untyped] | Riffer::Messages::User::FilePart]?
  # @rbs context: Hash[Symbol, untyped]?
  # @rbs tags: Hash[(String | Symbol), untyped]
  # @rbs return: Enumerator[Riffer::StreamEvents::Base, Riffer::Agent::Response]
  def self.stream(prompt = nil, files: nil, context: nil, tags: {})
    new(context: context).stream(prompt, files: files, tags: tags)
  end

  # @rbs hash: Hash[Symbol, untyped]
  # @rbs context: Hash[Symbol, untyped]?
  # @rbs session: Riffer::Agent::Session?
  # @rbs tool_resolver: ^(Hash[Symbol, untyped]) -> singleton(Riffer::Tool)
  # @rbs tool_runtime: (singleton(Riffer::Tools::Runtime) | Riffer::Tools::Runtime | Proc)?
  # @rbs provider: (Riffer::Providers::Base | Proc)?
  # @rbs return: Riffer::Agent
  def self.from_h(
    hash,
    context: nil,
    session: nil,
    tool_resolver: Riffer::Agent::Serializer::DEFAULT_TOOL_RESOLVER,
    tool_runtime: nil,
    provider: nil
  )
    Riffer::Agent::Serializer.from_h(
      hash,
      context: context,
      session: session,
      tool_resolver: tool_resolver,
      tool_runtime: tool_runtime,
      provider: provider,
    )
  end

  # @rbs json: String
  # @rbs context: Hash[Symbol, untyped]?
  # @rbs session: Riffer::Agent::Session?
  # @rbs tool_resolver: ^(Hash[Symbol, untyped]) -> singleton(Riffer::Tool)
  # @rbs tool_runtime: (singleton(Riffer::Tools::Runtime) | Riffer::Tools::Runtime | Proc)?
  # @rbs provider: (Riffer::Providers::Base | Proc)?
  # @rbs return: Riffer::Agent
  def self.from_json(
    json,
    context: nil,
    session: nil,
    tool_resolver: Riffer::Agent::Serializer::DEFAULT_TOOL_RESOLVER,
    tool_runtime: nil,
    provider: nil
  )
    Riffer::Agent::Serializer.from_json(
      json,
      context: context,
      session: session,
      tool_resolver: tool_resolver,
      tool_runtime: tool_runtime,
      provider: provider,
    )
  end

  # @rbs phase: Symbol
  # @rbs with: singleton(Riffer::Guardrail)
  # @rbs **options: untyped
  # @rbs return: void
  def self.guardrail(phase, with:, **options)
    config.add_guardrail(phase, klass: with, options: options)
  end

  # @rbs phase: Symbol
  # @rbs return: Array[Hash[Symbol, untyped]]
  def self.guardrails_for(phase)
    config.guardrails_for(phase)
  end

  attr_reader :session #: Riffer::Agent::Session # @dynamic session
  attr_reader :config #: Riffer::Agent::Config # @dynamic config
  attr_reader :instruction_message #: Riffer::Messages::System? # @dynamic instruction_message
  attr_reader :skills_message #: Riffer::Messages::System? # @dynamic skills_message
  attr_reader :context #: Riffer::Agent::Context # @dynamic context
  attr_reader :provider_name #: String # @dynamic provider_name
  attr_reader :model_name #: String # @dynamic model_name

  # Public so tests can pre-queue responses on Riffer::Providers::Mock.
  attr_reader :provider #: Riffer::Providers::Base # @dynamic provider

  attr_reader :structured_output #: Riffer::Agent::StructuredOutput? # @dynamic structured_output
  attr_reader :tools #: Array[singleton(Riffer::Tool)] # @dynamic tools
  attr_reader :tool_runtime #: Riffer::Tools::Runtime # @dynamic tool_runtime

  # @rbs session: Riffer::Agent::Session?
  # @rbs context: Hash[Symbol, untyped]?
  # @rbs config: Riffer::Agent::Config?
  # @rbs provider: (Riffer::Providers::Base | Proc)?
  # @rbs return: void
  def initialize(session: nil, context: nil, config: nil, provider: nil)
    @config = config || self.class.config
    @config = @config.dup.tap { |copy| copy.provider = provider } if provider
    @context = Riffer::Agent::Context.new(context || {})

    @provider_name, @model_name = resolve_provider_and_model
    @provider = resolve_provider

    @context.skills = resolve_skills

    @structured_output = resolve_structured_output
    @tools = resolve_tools
    @context.deferred_tools = resolve_deferred_tools
    @tool_runtime = resolve_tool_runtime

    @instruction_message = build_instruction_message
    @skills_message = build_skills_message

    # A caller-supplied session owns its contents (e.g. resumed history), so it
    # is not seeded.
    @session = session || Riffer::Agent::Session.new(messages: [@instruction_message, @skills_message].compact)
    @session.repair
  end

  # @rbs return: String
  def identifier
    config.identifier || self.class.identifier
  end

  # @rbs return: Array[singleton(Riffer::Tool)]
  def deferred_tools
    @context.deferred_tools || []
  end

  # @rbs prompt: String?
  # @rbs files: Array[Hash[Symbol, untyped] | Riffer::Messages::User::FilePart]?
  # @rbs tags: Hash[(String | Symbol), untyped]
  # @rbs return: Riffer::Agent::Response
  def generate(prompt = nil, files: nil, tags: {})
    Riffer::Agent::Run.generate(agent: self, prompt: prompt, files: files, tags: tags)
  end

  # @rbs prompt: String?
  # @rbs files: Array[Hash[Symbol, untyped] | Riffer::Messages::User::FilePart]?
  # @rbs tags: Hash[(String | Symbol), untyped]
  # @rbs return: Enumerator[Riffer::StreamEvents::Base, Riffer::Agent::Response]
  def stream(prompt = nil, files: nil, tags: {})
    if @structured_output
      raise Riffer::ArgumentError,
            "Structured output is not supported with streaming. Use #generate instead."
    end

    Riffer::Agent::Run.stream(agent: self, prompt: prompt, files: files, tags: tags)
  end

  # @rbs reason: (String | Symbol)?
  # @rbs return: void
  def interrupt!(reason = nil)
    throw :riffer_interrupt, reason
  end

  # @rbs return: Hash[Symbol, untyped]
  def to_h
    Riffer::Agent::Serializer.to_h(agent: self)
  end

  # The +*+ absorbs JSON's generator-state argument so
  # <tt>JSON.generate(agent)</tt> works.
  #
  # @rbs *: untyped
  # @rbs return: String
  def to_json(*)
    Riffer::Agent::Serializer.to_json(agent: self)
  end

  private

  # @rbs return: Riffer::Messages::System?
  def build_instruction_message
    content = Riffer::Helpers::CallOrValue.resolve(@config.instructions, context: @context)
    return nil if content.nil? || content.empty?

    Riffer::Messages::System.new(content)
  end

  # @rbs return: Riffer::Messages::System?
  def build_skills_message
    content = @context.skills&.system_prompt
    return nil if content.nil? || content.empty?

    Riffer::Messages::System.new(content)
  end

  # @rbs return: [String, String]
  def resolve_provider_and_model
    model_string = Riffer::Helpers::CallOrValue.resolve(@config.model, context: @context)
    raise Riffer::ArgumentError, "Invalid model string: #{model_string}" unless model_string.is_a?(String)

    provider_name, model_name = model_string.split("/", 2)

    unless provider_name.is_a?(String) && !provider_name.strip.empty? &&
           model_name.is_a?(String) && !model_name.strip.empty?
      raise Riffer::ArgumentError, "Invalid model string: #{model_string}"
    end

    [provider_name, model_name]
  end

  # @rbs return: Riffer::Providers::Base
  def resolve_provider
    return build_provider unless @config.provider

    provider = Riffer::Helpers::CallOrValue.resolve(@config.provider, context: @context)
    return provider if provider.is_a?(Riffer::Providers::Base)

    raise Riffer::ArgumentError, "provider must resolve to a Riffer::Providers::Base instance, got #{provider.class}"
  end

  # @rbs return: Riffer::Providers::Base
  def build_provider
    provider_class = Riffer::Providers::Repository.find(@provider_name)
    raise Riffer::ArgumentError, "Provider not found: #{@provider_name}" unless provider_class

    provider_class.new
  end

  # @rbs return: Riffer::Skills::Context?
  def resolve_skills
    skills_config = @config.skills_config
    return nil unless skills_config

    backend = skills_config.backend || Riffer.config.skills.default_backend
    return nil unless backend

    backend = Riffer::Helpers::CallOrValue.resolve(backend, context: @context)
    return nil if backend.list_skills.empty?

    skills = backend.list_skills.to_h { |s| [s.name, s] }
    adapter_class = skills_config.adapter || @provider.class.skills_adapter(@model_name)
    skill_activate_tool_class = skills_config.activate_tool || Riffer.config.skills.default_activate_tool

    skills_context = Riffer::Skills::Context.new(
      backend: backend,
      skills: skills,
      adapter: adapter_class.new(skill_activate_tool: skill_activate_tool_class),
    )

    if skills_config.activate
      names = Array(Riffer::Helpers::CallOrValue.resolve(skills_config.activate, context: @context))
      names.each { |name| skills_context.preactivate(name) }
    end

    skills_context
  end

  # @rbs return: Riffer::Agent::StructuredOutput?
  def resolve_structured_output
    params = @config.structured_output
    params ? Riffer::Agent::StructuredOutput.new(params, strategy: @config.structured_output_strategy) : nil
  end

  # @rbs return: Array[singleton(Riffer::Tool)]
  def resolve_tools
    tools = Riffer::Helpers::CallOrValue.resolve(@config.tools_config, context: @context, default: []).dup

    skills_config = @config.skills_config

    if skills_config && @context.skills&.activatable?
      skill_activate_tool_class = skills_config.activate_tool || Riffer.config.skills.default_activate_tool

      if tools.any? { |t| t.name == skill_activate_tool_class.name }
        raise Riffer::InvalidToolsError, "Tool name conflict with skill tools: #{skill_activate_tool_class.name}"
      end

      tools += [skill_activate_tool_class]
    end

    assert_distinct_tool_names!(tools)
    tools.each(&:validate_as_tool!)
    tools
  end

  # @rbs return: Array[singleton(Riffer::Tool)]
  def resolve_deferred_tools
    deferred = Riffer::Helpers::CallOrValue.resolve(@config.deferred_tools_config, context: @context, default: [])
    return deferred if deferred.empty?

    tools = @tools + deferred
    # The gateway goes on every request alongside the agent's tools, so no tool can share its name.
    tools += [Riffer::Providers::DeferredToolGateway::Tool] if @config.deferred_tools_strategy == :gateway
    assert_distinct_tool_names!(tools)
    deferred.each(&:validate_as_tool!)
    if @tools.empty?
      raise Riffer::InvalidToolsError,
            "Deferred tools need a tool in uses_tools to load them: #{deferred.map(&:name).join(', ')}"
    end

    deferred
  end

  # @rbs return: Riffer::Tools::Runtime
  def resolve_tool_runtime
    runtime = Riffer::Helpers::CallOrValue.resolve(@config.tool_runtime, context: @context)
    runtime.is_a?(Class) ? runtime.new : runtime
  end

  # @rbs tool_classes: Array[singleton(Riffer::Tool)]
  # @rbs return: void
  def assert_distinct_tool_names!(tool_classes)
    tally = Hash.new(0) #: Hash[String, Integer]
    tool_classes.each { |tc| tally[tc.name] += 1 }
    dupes = tally.filter_map { |name, n| name if n > 1 }
    return if dupes.empty?

    raise Riffer::InvalidToolsError, "Duplicate tool names: #{dupes.sort.join(', ')}"
  end
end
