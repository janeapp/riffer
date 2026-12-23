# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Tools::Runtime::Inline < Riffer::Tools::Runtime
  #--
  # @rbs return: void
  def initialize
    super(runner: Riffer::Runner::Sequential.new)
  end
end
