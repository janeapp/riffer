# frozen_string_literal: true
# rbs_inline: enabled

require "securerandom"

class Riffer::Messages::Base
  extend Riffer::Registrable

  # @rbs self.@identifier: String?

  # @rbs value: (String | Symbol)?
  # @rbs return: String?
  def self.identifier(value = nil)
    return @identifier if value.nil?

    # +from_hash+ only searches the direct subclasses of a role class, so any other class would
    # save a type that never loads back.
    unless superclass&.superclass.equal?(Riffer::Messages::Base)
      raise Riffer::ArgumentError,
            "#{self} must be a direct subclass of a role class, such as Riffer::Messages::User, to set an identifier"
    end

    @identifier = value.to_s
  end

  # @rbs msg: Hash[Symbol, untyped] | Riffer::Messages::Base
  # @rbs return: Riffer::Messages::Base
  def self.from_hash(msg)
    return msg if msg.is_a?(Riffer::Messages::Base)

    raise Riffer::ArgumentError, "Message hash must include a 'role' key" if msg[:role].nil? || msg[:role].empty?

    role_class = case msg[:role].to_sym
                 when :user then Riffer::Messages::User
                 when :assistant then Riffer::Messages::Assistant
                 when :system then Riffer::Messages::System
                 when :tool then Riffer::Messages::Tool
                 else raise Riffer::ArgumentError, "Unknown message role: #{msg[:role]}"
                 end

    (role_class.find(msg[:type].to_s) || role_class).from_hash(msg)
  end

  attr_reader :content #: String # @dynamic content

  attr_reader :id #: String? # @dynamic id

  # @rbs content: String
  # @rbs id: String?
  # @rbs return: void
  def initialize(content, id: nil)
    @content = content
    @id = id || generate_id
  end

  # @rbs return: Hash[Symbol, untyped]
  def to_h
    hash = { role: role, content: content } #: Hash[Symbol, untyped]
    hash[:type] = self.class.identifier if self.class.identifier
    hash[:id] = id if id
    hash
  end

  # @rbs return: Symbol
  def role
    raise NotImplementedError, "Subclasses must implement #role"
  end

  # @rbs return: bool
  def has_tool_calls?
    false
  end

  # @rbs other: untyped
  # @rbs return: Riffer::Messages::Base
  def +(other)
    raise NotImplementedError, "Subclasses must implement #+"
  end

  private

  # @rbs return: String?
  def generate_id
    case Riffer.config.message_id_strategy
    when :uuid then SecureRandom.uuid
    when :uuidv7 then SecureRandom.uuid_v7
    end
  end
end
