# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Providers::Repository
  extend self

  # @rbs @registrations: Hash[Symbol, ^() -> singleton(Riffer::Providers::Base)]
  # @rbs @key_for: Hash[singleton(Riffer::Providers::Base), Symbol]?

  REPO = {
    alibaba: -> { Riffer::Providers::Alibaba },
    amazon_bedrock: -> { Riffer::Providers::AmazonBedrock },
    anthropic: -> { Riffer::Providers::Anthropic },
    anthropic_vertex: -> { Riffer::Providers::AnthropicVertex },
    azure: -> { Riffer::Providers::Azure },
    baseten: -> { Riffer::Providers::Baseten },
    cerebras: -> { Riffer::Providers::Cerebras },
    deepinfra: -> { Riffer::Providers::DeepInfra },
    deepseek: -> { Riffer::Providers::DeepSeek },
    fireworks: -> { Riffer::Providers::Fireworks },
    gemini: -> { Riffer::Providers::Gemini },
    google_cloud: -> { Riffer::Providers::GoogleCloud },
    groq: -> { Riffer::Providers::Groq },
    hugging_face: -> { Riffer::Providers::HuggingFace },
    minimax: -> { Riffer::Providers::MiniMax },
    mistral: -> { Riffer::Providers::Mistral },
    moonshot: -> { Riffer::Providers::Moonshot },
    nebius: -> { Riffer::Providers::Nebius },
    novita: -> { Riffer::Providers::Novita },
    ollama: -> { Riffer::Providers::Ollama },
    openai: -> { Riffer::Providers::OpenAI },
    openrouter: -> { Riffer::Providers::OpenRouter },
    perplexity: -> { Riffer::Providers::Perplexity },
    sambanova: -> { Riffer::Providers::SambaNova },
    together: -> { Riffer::Providers::Together },
    vercel: -> { Riffer::Providers::Vercel },
    xai: -> { Riffer::Providers::XAI },
    zai: -> { Riffer::Providers::ZAI },
    mock: -> { Riffer::Providers::Mock },
  }.freeze #: Hash[Symbol, ^() -> singleton(Riffer::Providers::Base)]

  @registrations = {} #: Hash[Symbol, ^() -> singleton(Riffer::Providers::Base)]

  # Not synchronized — register during boot, before concurrent generation
  # begins.
  #
  # @rbs identifier: String | Symbol
  # @rbs &factory: () -> singleton(Riffer::Providers::Base)
  # @rbs return: void
  def register(identifier, &factory)
    @registrations[identifier.to_sym] = factory
    @key_for = nil
  end

  # @rbs identifier: String | Symbol
  # @rbs return: void
  def unregister(identifier)
    @registrations.delete(identifier.to_sym)
    @key_for = nil
  end

  # @rbs identifier: String | Symbol
  # @rbs return: singleton(Riffer::Providers::Base)?
  def find(identifier)
    key = identifier.to_sym
    (@registrations[key] || REPO[key])&.call
  end

  # @rbs provider_class: singleton(Riffer::Providers::Base)
  # @rbs return: Symbol?
  def key_for(provider_class)
    (@key_for ||= build_key_index)[provider_class]
  end

  private

  # @rbs return: Hash[singleton(Riffer::Providers::Base), Symbol]
  def build_key_index
    REPO.merge(@registrations).to_h { |key, factory| [factory.call, key] }
  end
end
