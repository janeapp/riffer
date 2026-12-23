# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Providers::Repository
  extend self

  # @rbs @registrations: Hash[Symbol, ^() -> singleton(Riffer::Providers::Base)]
  # @rbs @key_for: Hash[singleton(Riffer::Providers::Base), Symbol]?

  REPO = {
    amazon_bedrock: -> { Riffer::Providers::AmazonBedrock },
    anthropic: -> { Riffer::Providers::Anthropic },
    anthropic_vertex: -> { Riffer::Providers::AnthropicVertex },
    azure: -> { Riffer::Providers::Azure },
    gemini: -> { Riffer::Providers::Gemini },
    google_cloud: -> { Riffer::Providers::GoogleCloud },
    openai: -> { Riffer::Providers::OpenAI },
    openrouter: -> { Riffer::Providers::OpenRouter },
    mock: -> { Riffer::Providers::Mock },
  }.freeze #: Hash[Symbol, ^() -> singleton(Riffer::Providers::Base)]

  @registrations = {} #: Hash[Symbol, ^() -> singleton(Riffer::Providers::Base)]

  # Not synchronized — register during boot, before concurrent generation
  # begins.
  #--
  # @rbs identifier: String | Symbol
  # @rbs &factory: () -> singleton(Riffer::Providers::Base)
  # @rbs return: void
  def register(identifier, &factory)
    @registrations[identifier.to_sym] = factory
    @key_for = nil
  end

  #--
  # @rbs identifier: String | Symbol
  # @rbs return: void
  def unregister(identifier)
    @registrations.delete(identifier.to_sym)
    @key_for = nil
  end

  #--
  # @rbs identifier: String | Symbol
  # @rbs return: singleton(Riffer::Providers::Base)?
  def find(identifier)
    key = identifier.to_sym
    factory = @registrations[key] || REPO[key]
    return factory.call if factory

    find_deprecated(key)
  end

  #--
  # @rbs provider_class: singleton(Riffer::Providers::Base)
  # @rbs return: Symbol?
  def key_for(provider_class)
    (@key_for ||= build_key_index)[provider_class]
  end

  private

  #--
  # @rbs key: Symbol
  # @rbs return: singleton(Riffer::Providers::Base)?
  def find_deprecated(key)
    return unless key == :azure_openai

    Riffer::Deprecation.warn(
      id: :azure_openai_prefix,
      message: "The azure_openai provider identifier is deprecated and will be removed; use azure, as in " \
               "\"azure/my-deployment\".",
    )
    Riffer::Providers::Azure
  end

  #--
  # @rbs return: Hash[singleton(Riffer::Providers::Base), Symbol]
  def build_key_index
    REPO.merge(@registrations).to_h { |key, factory| [factory.call, key] }
  end
end
