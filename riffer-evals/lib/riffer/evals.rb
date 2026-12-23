# frozen_string_literal: true
# rbs_inline: enabled

require "riffer"
require "zeitwerk"

loader = Zeitwerk::Loader.for_gem_extension(Riffer)
loader.setup

module Riffer::Evals
  extend self

  # @rbs @config: Riffer::Evals::Config?

  #--
  # @rbs return: Riffer::Evals::Config
  def config
    @config ||= Config.new
  end

  #--
  # @rbs &: ?(Riffer::Evals::Config) -> void
  # @rbs return: void
  def configure
    yield config if block_given?
  end
end
