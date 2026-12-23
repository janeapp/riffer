# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Guardrail
  #--
  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs context: untyped
  # @rbs return: Riffer::Guardrails::Result
  def process_input(messages, context:)
    pass(messages)
  end

  #--
  # @rbs response: Riffer::Messages::Assistant
  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs context: untyped
  # @rbs return: Riffer::Guardrails::Result
  def process_output(response, messages:, context:)
    pass(response)
  end

  #--
  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs context: untyped
  # @rbs return: Riffer::Guardrails::Result
  def process_downloaded_files(messages, context:)
    pass(messages)
  end

  # Used as the tracing span suffix and the <tt>riffer.guardrail.name</tt>
  # attribute.
  #--
  # @rbs return: String
  def name
    Riffer::Helpers::Identifier.for(self.class)
  end

  protected

  #--
  # @rbs data: untyped
  # @rbs return: Riffer::Guardrails::Result
  def pass(data)
    Riffer::Guardrails::Result.pass(data)
  end

  #--
  # @rbs data: untyped
  # @rbs return: Riffer::Guardrails::Result
  def transform(data)
    Riffer::Guardrails::Result.transform(data)
  end

  #--
  # @rbs reason: String
  # @rbs metadata: Hash[Symbol, untyped]?
  # @rbs return: Riffer::Guardrails::Result
  def block(reason, metadata: nil)
    Riffer::Guardrails::Result.block(reason, metadata: metadata)
  end
end
