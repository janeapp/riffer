# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Config
  VALID_MESSAGE_ID_STRATEGIES = %i[none uuid uuidv7].freeze

  # @rbs @catalog: Riffer::Catalog?

  attr_reader :amazon_bedrock #: Riffer::Config::AmazonBedrock # @dynamic amazon_bedrock

  attr_reader :anthropic #: Riffer::Config::Anthropic # @dynamic anthropic

  attr_reader :azure #: Riffer::Config::Azure # @dynamic azure

  # @rbs return: Riffer::Config::Azure
  def azure_openai
    Riffer::Deprecation.warn(
      id: :azure_openai_config,
      message: "config.azure_openai is deprecated and will be removed; use config.azure.",
    )
    azure
  end

  attr_reader :gemini #: Riffer::Config::Gemini # @dynamic gemini

  attr_reader :google_cloud #: Riffer::Config::GoogleCloud # @dynamic google_cloud

  attr_reader :openai #: Riffer::Config::OpenAI # @dynamic openai

  attr_reader :openrouter #: Riffer::Config::OpenRouter # @dynamic openrouter

  attr_reader :tool_runtime #: (singleton(Riffer::Tools::Runtime) | Riffer::Tools::Runtime | Proc) # @dynamic tool_runtime

  # @rbs value: singleton(Riffer::Tools::Runtime) | Riffer::Tools::Runtime | Proc
  # @rbs return: void
  def tool_runtime=(value)
    valid = (value.is_a?(Class) && value < Riffer::Tools::Runtime) ||
            value.is_a?(Riffer::Tools::Runtime) || value.is_a?(Proc)
    unless valid
      raise Riffer::ArgumentError,
            "tool_runtime must be a Riffer::Tools::Runtime subclass, instance, or a Proc"
    end

    @tool_runtime = value
  end

  attr_reader :skills #: Riffer::Config::Skills # @dynamic skills

  attr_reader :tracing #: Riffer::Config::Tracing # @dynamic tracing

  attr_reader :files #: Riffer::Config::Files # @dynamic files

  attr_reader :future #: Riffer::Config::Future # @dynamic future

  attr_reader :catalog_files #: Array[String] # @dynamic catalog_files

  # @rbs paths: Array[untyped]
  # @rbs return: void
  def catalog_files=(paths)
    valid = paths.is_a?(Array) && paths.all? { |path| path.is_a?(String) || path.respond_to?(:to_path) }
    raise Riffer::ArgumentError, "catalog_files must be an Array of file paths" unless valid

    @catalog_files = paths.map(&:to_s).freeze
    @catalog = nil
  end

  # @rbs return: Riffer::Catalog
  def catalog
    @catalog ||= Riffer::Catalog.load(@catalog_files)
  end

  # @rbs return: Riffer::Catalog
  def reload_catalog
    @catalog = Riffer::Catalog.load(@catalog_files)
  end

  attr_reader :stream_request_bodies #: bool # @dynamic stream_request_bodies

  # @rbs value: untyped
  # @rbs return: void
  def stream_request_bodies=(value)
    @stream_request_bodies = Riffer::Helpers::Boolean.coerce(value, attribute: "stream_request_bodies")
  end

  # When not +:none+, seeded messages passed to +Riffer::Agent#generate+ must
  # carry their own +id+.
  attr_reader :message_id_strategy #: Symbol # @dynamic message_id_strategy

  # @rbs value: Symbol
  # @rbs return: void
  def message_id_strategy=(value)
    unless VALID_MESSAGE_ID_STRATEGIES.include?(value)
      raise Riffer::ArgumentError,
            "message_id_strategy must be one of #{VALID_MESSAGE_ID_STRATEGIES.inspect}, got #{value.inspect}"
    end
    @message_id_strategy = value
  end

  attr_reader :deprecations #: (Symbol | ^(Riffer::Deprecation::Event) -> void) # @dynamic deprecations

  # @rbs value: Symbol | ^(Riffer::Deprecation::Event) -> void
  # @rbs return: void
  def deprecations=(value)
    unless Riffer::Deprecation::MODES.include?(value) || value.respond_to?(:call)
      raise Riffer::ArgumentError,
            "deprecations must be one of #{Riffer::Deprecation::MODES.inspect} or a callable, got #{value.inspect}"
    end
    @deprecations = value
  end

  attr_reader :silenced_deprecations #: Array[Symbol] # @dynamic silenced_deprecations

  # @rbs ids: Array[Symbol]
  # @rbs return: void
  def silenced_deprecations=(ids)
    unless ids.is_a?(Array) && ids.all?(Symbol)
      raise Riffer::ArgumentError, "silenced_deprecations must be an Array of Symbols, got #{ids.inspect}"
    end

    @silenced_deprecations = ids.dup.freeze
  end

  # @rbs return: void
  def initialize
    @amazon_bedrock = AmazonBedrock.new
    @anthropic = Anthropic.new
    @azure = Azure.new
    @gemini = Gemini.new
    @google_cloud = GoogleCloud.new
    @openai = OpenAI.new
    @openrouter = OpenRouter.new
    @tool_runtime = Riffer::Tools::Runtime::Inline.new
    @skills = Skills.new
    @tracing = Tracing.new
    @files = Files.new
    @future = Future.new
    @stream_request_bodies = false
    no_files = [] #: Array[String]
    @catalog_files = no_files.freeze
    @message_id_strategy = :none
    @deprecations = :warn
    no_ids = [] #: Array[Symbol]
    @silenced_deprecations = no_ids.freeze
  end
end
