# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Providers
  Request = Data.define(
    :messages, #: Array[Riffer::Messages::Base]
    :model, #: String?
    :options, #: Hash[Symbol, untyped]
    :catalog_key, #: String?
  )
end
