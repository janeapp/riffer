# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Tools::Runtime::Fibers < Riffer::Tools::Runtime
  #--
  # @rbs max_concurrency: Integer?
  # @rbs return: void
  def initialize(max_concurrency: nil)
    super(runner: Riffer::Runner::Fibers.new(max_concurrency: max_concurrency))
  end
end
