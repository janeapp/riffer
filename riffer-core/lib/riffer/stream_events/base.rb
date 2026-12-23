# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::StreamEvents::Base
  attr_reader :role #: Symbol # @dynamic role

  #--
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(role: :assistant)
    @role = role
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    raise NotImplementedError, "Subclasses must implement #to_h"
  end
end
