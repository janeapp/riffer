# frozen_string_literal: true
# rbs_inline: enabled

# Stands in the requested model for a stream that reports none, so the
# streamed assistant message always carries one, as a generated one does.
class Riffer::Providers::ModelFallbackSink
  # @rbs @sink: Riffer::Providers::_EventSink
  # @rbs @reported: bool

  #--
  #: (Riffer::Providers::_EventSink) -> void
  def initialize(sink)
    @sink = sink
    @reported = false
  end

  #--
  #: (Riffer::StreamEvents::Base) -> self
  def <<(event)
    @reported ||= event.is_a?(Riffer::StreamEvents::ModelDone)
    @sink << event
    self
  end

  #--
  #: (String?) -> void
  def finish(requested_model)
    return if @reported || requested_model.nil?

    @sink << Riffer::StreamEvents::ModelDone.new(model: requested_model)
  end
end
