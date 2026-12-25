# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Messages::User < Riffer::Messages::Base
  # @rbs msg: Hash[Symbol, untyped] | Riffer::Messages::User
  # @rbs return: Riffer::Messages::User
  def self.from_hash(msg)
    return msg if msg.is_a?(Riffer::Messages::User)

    files = (msg[:files] || []).map { |f| Riffer::Messages::User::FilePart.from_hash(f) }
    # An empty prompt is "", which a source that drops blank strings omits.
    new(msg[:content] || "", id: msg[:id], files: files)
  end

  attr_reader :files #: Array[Riffer::Messages::User::FilePart] # @dynamic files

  # @rbs content: String
  # @rbs id: String?
  # @rbs files: Array[Riffer::Messages::User::FilePart]
  # @rbs return: void
  def initialize(content, id: nil, files: [])
    super(content, id: id)
    @files = files
  end

  # @rbs return: Symbol
  def role
    :user
  end

  # @rbs other: Riffer::Messages::User
  # @rbs return: Riffer::Messages::User
  def +(other)
    Riffer::Messages::User.new("#{content}\n\n#{other.content}", files: files + other.files)
  end

  # @rbs return: Hash[Symbol, untyped]
  def to_h
    hash = { role: role, content: content } #: Hash[Symbol, untyped]
    hash[:type] = self.class.identifier if self.class.identifier
    hash[:id] = id if id
    hash[:files] = files.map(&:to_h) unless files.empty?
    hash
  end
end
