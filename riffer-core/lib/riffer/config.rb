# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Config
  VALID_MESSAGE_ID_STRATEGIES = %i[none uuid uuidv7].freeze

  # @rbs @catalog: Riffer::Catalog?

  attr_reader :alibaba #: Riffer::Config::Provider # @dynamic alibaba

  attr_reader :amazon_bedrock #: Riffer::Config::AmazonBedrock # @dynamic amazon_bedrock

  attr_reader :anthropic #: Riffer::Config::Provider # @dynamic anthropic

  attr_reader :azure #: Riffer::Config::Azure # @dynamic azure

  attr_reader :baseten #: Riffer::Config::Provider # @dynamic baseten

  attr_reader :cerebras #: Riffer::Config::Provider # @dynamic cerebras

  attr_reader :deepinfra #: Riffer::Config::Provider # @dynamic deepinfra

  attr_reader :deepseek #: Riffer::Config::Provider # @dynamic deepseek

  attr_reader :fireworks #: Riffer::Config::Provider # @dynamic fireworks

  attr_reader :gemini #: Riffer::Config::Provider # @dynamic gemini

  attr_reader :google_cloud #: Riffer::Config::GoogleCloud # @dynamic google_cloud

  attr_reader :groq #: Riffer::Config::Provider # @dynamic groq

  attr_reader :hugging_face #: Riffer::Config::Provider # @dynamic hugging_face

  attr_reader :minimax #: Riffer::Config::Provider # @dynamic minimax

  attr_reader :mistral #: Riffer::Config::Provider # @dynamic mistral

  attr_reader :moonshot #: Riffer::Config::Provider # @dynamic moonshot

  attr_reader :nebius #: Riffer::Config::Provider # @dynamic nebius

  attr_reader :novita #: Riffer::Config::Provider # @dynamic novita

  attr_reader :ollama #: Riffer::Config::Provider # @dynamic ollama

  attr_reader :openai #: Riffer::Config::OpenAI # @dynamic openai

  attr_reader :openrouter #: Riffer::Config::OpenRouter # @dynamic openrouter

  attr_reader :perplexity #: Riffer::Config::Provider # @dynamic perplexity

  attr_reader :sambanova #: Riffer::Config::Provider # @dynamic sambanova

  attr_reader :together #: Riffer::Config::Provider # @dynamic together

  attr_reader :vercel #: Riffer::Config::Provider # @dynamic vercel

  attr_reader :xai #: Riffer::Config::Provider # @dynamic xai

  attr_reader :zai #: Riffer::Config::Provider # @dynamic zai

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
    @alibaba = Provider.new
    @amazon_bedrock = AmazonBedrock.new
    @anthropic = Provider.new
    @azure = Azure.new
    @baseten = Provider.new
    @cerebras = Provider.new
    @deepinfra = Provider.new
    @deepseek = Provider.new
    @fireworks = Provider.new
    @gemini = Provider.new
    @google_cloud = GoogleCloud.new
    @groq = Provider.new
    @hugging_face = Provider.new
    @minimax = Provider.new
    @mistral = Provider.new
    @moonshot = Provider.new
    @nebius = Provider.new
    @novita = Provider.new
    @ollama = Provider.new
    @openai = OpenAI.new
    @openrouter = OpenRouter.new
    @perplexity = Provider.new
    @sambanova = Provider.new
    @together = Provider.new
    @vercel = Provider.new
    @xai = Provider.new
    @zai = Provider.new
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
