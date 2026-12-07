# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::StreamEvents::ModelDone < Riffer::StreamEvents::Base
  attr_reader :model #: String # @dynamic model

  #--
  #: (model: String, ?role: Symbol) -> void
  def initialize(model:, role: :assistant)
    super(role: role)
    @model = model
  end

  #--
  #: () -> Hash[Symbol, untyped]
  def to_h
    { role: @role, model: @model }
  end
end
