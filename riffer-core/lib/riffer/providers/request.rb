# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Providers
  # @dynamic self.const_missing

  Request = Data.define(
    :messages, #: Array[Riffer::Messages::Base]
    :model, #: String?
    # Every tool the model may name in its response, deferred ones included; the tools to send are in +options+.
    :tools, #: Array[singleton(Riffer::Tool)]
    :options, #: Hash[Symbol, untyped]
  )
end
