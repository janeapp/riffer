# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Helpers::CallOrValue
  extend self

  #--
  # @rbs thing: untyped
  # @rbs context: untyped
  # @rbs default: untyped
  # @rbs return: untyped
  def resolve(thing, context: nil, default: nil)
    return default if thing.nil?
    return thing unless thing.is_a?(Proc)

    thing.arity.zero? ? thing.call : thing.call(context)
  end
end
