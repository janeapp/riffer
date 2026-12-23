# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Runner
  #--
  # @rbs items: Array[untyped]
  # @rbs context: Riffer::Agent::Context?
  # @rbs &block: (untyped) -> untyped
  # @rbs return: Array[untyped]
  def map(items, context:, &block)
    raise NotImplementedError, "#{self.class} must implement #map"
  end
end
