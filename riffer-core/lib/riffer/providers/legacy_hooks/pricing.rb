# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Providers::LegacyHooks::Pricing
  # @rbs @current_model: String?

  private

  # @rbs usage: Riffer::Providers::TokenUsage
  # @rbs model: String?
  # @rbs return: Riffer::Providers::TokenUsage
  def apply_pricing(usage, model = @current_model)
    super # steep:ignore UnexpectedSuper
  end
end
