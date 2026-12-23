# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Runner::Sequential < Riffer::Runner
  #--
  # @rbs items: Array[untyped]
  # @rbs context: Riffer::Agent::Context?
  # @rbs &: (untyped) -> untyped
  # @rbs return: Array[untyped]
  def map(items, context:, &)
    items.map(&)
  end
end
