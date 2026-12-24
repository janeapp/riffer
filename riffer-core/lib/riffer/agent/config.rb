# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Agent::Config
  DEFAULT_MAX_STEPS = 16 #: Integer
  STRUCTURED_OUTPUT_STRATEGIES = %i[native prompted].freeze #: Array[Symbol]
  DEFERRED_TOOLS_STRATEGIES = %i[native gateway].freeze #: Array[Symbol]

  REASONING_LEVELS = %i[off low medium high xhigh max].freeze #: Array[Symbol]

  # @rbs @tool_runtime: (singleton(Riffer::Tools::Runtime) | Riffer::Tools::Runtime | Proc)?

  attr_reader :identifier #: String? # @dynamic identifier
  attr_reader :model #: (String | Proc)? # @dynamic model
  attr_reader :provider #: (Riffer::Providers::Base | Proc)? # @dynamic provider
  attr_reader :instructions #: (String | Proc)? # @dynamic instructions
  attr_accessor :model_options #: Hash[Symbol, untyped] # @dynamic model_options, model_options=
  attr_reader :structured_output #: Riffer::Params? # @dynamic structured_output
  attr_reader :structured_output_strategy #: Symbol # @dynamic structured_output_strategy
  attr_accessor :max_steps #: Numeric? # @dynamic max_steps, max_steps=
  attr_reader :reasoning #: Symbol? # @dynamic reasoning
  attr_accessor :tools_config #: (Array[singleton(Riffer::Tool)] | Proc)? # @dynamic tools_config, tools_config=
  attr_accessor :deferred_tools_config #: (Array[singleton(Riffer::Tool)] | Proc)? # @dynamic deferred_tools_config, deferred_tools_config=
  attr_reader :deferred_tools_strategy #: Symbol # @dynamic deferred_tools_strategy
  attr_accessor :skills_config #: Riffer::Skills::Config? # @dynamic skills_config, skills_config=
  attr_reader :guardrails #: Hash[Symbol, Array[Hash[Symbol, untyped]]] # @dynamic guardrails

  # @rbs identifier: String?
  # @rbs model: (String | Proc)?
  # @rbs provider: (Riffer::Providers::Base | Proc)?
  # @rbs instructions: (String | Proc)?
  # @rbs model_options: Hash[Symbol, untyped]
  # @rbs structured_output: Riffer::Params?
  # @rbs structured_output_strategy: Symbol
  # @rbs max_steps: Numeric?
  # @rbs reasoning: (Symbol | String)?
  # @rbs tools_config: (Array[singleton(Riffer::Tool)] | Proc)?
  # @rbs deferred_tools_config: (Array[singleton(Riffer::Tool)] | Proc)?
  # @rbs deferred_tools_strategy: Symbol
  # @rbs tool_runtime: (singleton(Riffer::Tools::Runtime) | Riffer::Tools::Runtime | Proc)?
  # @rbs skills_config: Riffer::Skills::Config?
  # @rbs guardrails: Hash[Symbol, Array[Hash[Symbol, untyped]]]
  # @rbs return: void
  def initialize(
    identifier: nil,
    model: nil,
    provider: nil,
    instructions: nil,
    model_options: {},
    structured_output: nil,
    structured_output_strategy: :native,
    max_steps: DEFAULT_MAX_STEPS,
    reasoning: nil,
    tools_config: nil,
    deferred_tools_config: nil,
    deferred_tools_strategy: :native,
    tool_runtime: nil,
    skills_config: nil,
    guardrails: { before: [], after: [] }
  )
    @model_options = model_options
    @max_steps = max_steps
    @tools_config = tools_config
    @deferred_tools_config = deferred_tools_config
    @skills_config = skills_config
    @guardrails = guardrails
    self.identifier = identifier
    self.model = model
    self.provider = provider
    self.instructions = instructions
    self.structured_output = structured_output
    self.structured_output_strategy = structured_output_strategy
    self.deferred_tools_strategy = deferred_tools_strategy
    self.reasoning = reasoning
    self.tool_runtime = tool_runtime if tool_runtime
  end

  # @rbs value: untyped
  # @rbs return: String?
  def identifier=(value)
    @identifier = value&.to_s
  end

  # @rbs value: Riffer::Params?
  # @rbs return: Riffer::Params?
  def structured_output=(value)
    unless value.nil? || value.is_a?(Riffer::Params)
      raise Riffer::ArgumentError, "structured_output must be a Riffer::Params"
    end

    @structured_output = value
  end

  # @rbs value: Symbol
  # @rbs return: Symbol
  def structured_output_strategy=(value)
    unless STRUCTURED_OUTPUT_STRATEGIES.include?(value)
      raise Riffer::ArgumentError,
            "structured_output_strategy must be one of #{STRUCTURED_OUTPUT_STRATEGIES.inspect}, got #{value.inspect}"
    end

    @structured_output_strategy = value
  end

  # @rbs value: Symbol
  # @rbs return: Symbol
  def deferred_tools_strategy=(value)
    unless DEFERRED_TOOLS_STRATEGIES.include?(value)
      raise Riffer::ArgumentError,
            "deferred_tools_strategy must be one of #{DEFERRED_TOOLS_STRATEGIES.inspect}, got #{value.inspect}"
    end

    @deferred_tools_strategy = value
  end

  # @rbs value: (Symbol | String)?
  # @rbs return: Symbol?
  def reasoning=(value)
    level = value&.to_s&.to_sym
    unless level.nil? || REASONING_LEVELS.include?(level)
      raise Riffer::ArgumentError, "reasoning must be one of #{REASONING_LEVELS.join(', ')}, got #{value.inspect}"
    end

    @reasoning = level
  end

  # @rbs return: singleton(Riffer::Tools::Runtime) | Riffer::Tools::Runtime | Proc
  def tool_runtime
    # Resolved here rather than at construction so a copy can tell an inherited
    # runtime from a defaulted one.
    @tool_runtime || Riffer.config.tool_runtime
  end

  # @rbs value: singleton(Riffer::Tools::Runtime) | Riffer::Tools::Runtime | Proc
  # @rbs return: singleton(Riffer::Tools::Runtime) | Riffer::Tools::Runtime | Proc
  def tool_runtime=(value)
    valid = (value.is_a?(Class) && value < Riffer::Tools::Runtime) ||
            value.is_a?(Riffer::Tools::Runtime) || value.is_a?(Proc)
    unless valid
      raise Riffer::ArgumentError,
            "tool_runtime must be a Riffer::Tools::Runtime subclass, instance, or a Proc"
    end

    @tool_runtime = value
  end

  # @rbs value: (String | Proc)?
  # @rbs return: (String | Proc)?
  def model=(value)
    validate_string_or_proc!(value, "model")
    @model = value
  end

  # @rbs value: (Riffer::Providers::Base | Proc)?
  # @rbs return: (Riffer::Providers::Base | Proc)?
  def provider=(value)
    unless value.nil? || value.is_a?(Riffer::Providers::Base) || value.is_a?(Proc)
      raise Riffer::ArgumentError, "provider must be a Riffer::Providers::Base instance or a Proc"
    end

    @provider = value
  end

  # @rbs value: (String | Proc)?
  # @rbs return: (String | Proc)?
  def instructions=(value)
    validate_string_or_proc!(value, "instructions")
    @instructions = value
  end

  # @rbs phase: Symbol
  # @rbs klass: singleton(Riffer::Guardrail)
  # @rbs options: Hash[Symbol, untyped]
  # @rbs return: void
  def add_guardrail(phase, klass:, options: {})
    valid_phases = [*Riffer::Guardrails::PHASES, :around]
    raise Riffer::ArgumentError, "Invalid guardrail phase: #{phase}" unless valid_phases.include?(phase)
    unless klass.is_a?(Class) && klass <= Riffer::Guardrail
      raise Riffer::ArgumentError,
            "Guardrail must be a Riffer::Guardrail subclass"
    end

    cfg = { class: klass, options: options }
    case phase
    when :before
      @guardrails[:before] << cfg
    when :after
      @guardrails[:after] << cfg
    when :after_files_download
      (@guardrails[:after_files_download] ||= []) << cfg
    when :around
      @guardrails[:before] << cfg
      @guardrails[:after] << cfg
    end
  end

  # @rbs phase: Symbol
  # @rbs return: Array[Hash[Symbol, untyped]]
  def guardrails_for(phase)
    @guardrails[phase] || []
  end

  private

  # @rbs source: Riffer::Agent::Config
  # @rbs return: void
  def initialize_copy(source)
    super
    # A shallow copy would share collections, letting a declaration on either
    # config reach the other; entries nest (guardrail +:options+).
    @model_options = Riffer::Helpers::DeepDup.call(source.model_options)
    @guardrails = Riffer::Helpers::DeepDup.call(source.guardrails)
    @tools_config = Riffer::Helpers::DeepDup.call(source.tools_config)
    @deferred_tools_config = Riffer::Helpers::DeepDup.call(source.deferred_tools_config)
    @skills_config = source.skills_config&.dup
    @structured_output = source.structured_output&.dup
  end

  # @rbs value: untyped
  # @rbs name: String
  # @rbs return: void
  def validate_string_or_proc!(value, name)
    return if value.nil? || value.is_a?(Proc)
    raise Riffer::ArgumentError, "#{name} must be a String" unless value.is_a?(String)
    raise Riffer::ArgumentError, "#{name} cannot be empty" if value.strip.empty?
  end
end
