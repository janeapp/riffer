# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Providers
  #--
  # @rbs name: Symbol
  # @rbs return: untyped
  def self.const_missing(name)
    return super unless name == :AzureOpenAI

    Riffer::Deprecation.warn(
      id: :azure_openai_class,
      message: "Riffer::Providers::AzureOpenAI is deprecated and will be removed; use Riffer::Providers::Azure.",
    )
    Azure
  end
end
