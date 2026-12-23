# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Wire
  extend self

  TOOL_NAME_SEPARATOR = "__" #: String

  #--
  # @rbs name: String
  # @rbs return: String
  def encode_tool_name(name)
    name.gsub("/", TOOL_NAME_SEPARATOR)
  end

  #--
  # @rbs wire_name: String
  # @rbs tools: Array[singleton(Riffer::Tool)]
  # @rbs return: String
  def decode_tool_name(wire_name, tools:)
    tool = tools.find { |t| encode_tool_name(t.name) == wire_name }
    tool ? tool.name : wire_name
  end
end
