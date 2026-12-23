# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::StreamEvents::ToolExecutionDone < Riffer::StreamEvents::Base
  attr_reader :call_id #: String # @dynamic call_id

  attr_reader :name #: String # @dynamic name

  attr_reader :arguments #: String # @dynamic arguments

  attr_reader :content #: String # @dynamic content

  attr_reader :error #: String? # @dynamic error

  attr_reader :error_type #: Symbol? # @dynamic error_type

  # In seconds.
  attr_reader :duration #: Float # @dynamic duration

  attr_reader :token_usage #: Riffer::Providers::TokenUsage? # @dynamic token_usage

  #--
  # @rbs call_id: String
  # @rbs name: String
  # @rbs arguments: String
  # @rbs content: String
  # @rbs error: String?
  # @rbs error_type: Symbol?
  # @rbs duration: Float
  # @rbs token_usage: Riffer::Providers::TokenUsage?
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(
    call_id:,
    name:,
    arguments:,
    content:,
    error:,
    error_type:,
    duration:,
    token_usage: nil,
    role: :tool
  )
    super(role: role)
    @call_id = call_id
    @name = name
    @arguments = arguments
    @content = content
    @error = error
    @error_type = error_type
    @duration = duration
    @token_usage = token_usage
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    {
      role: @role,
      call_id: @call_id,
      name: @name,
      arguments: @arguments,
      content: @content,
      error: @error,
      error_type: @error_type,
      duration: @duration,
      token_usage: @token_usage&.to_h,
    }
  end
end
