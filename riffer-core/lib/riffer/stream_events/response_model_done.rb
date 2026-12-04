# frozen_string_literal: true
# rbs_inline: enabled

# The model the provider reports serving the response, which can differ from the requested one (an alias or a router).
class Riffer::StreamEvents::ResponseModelDone < Riffer::StreamEvents::Base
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
