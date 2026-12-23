# frozen_string_literal: true
# rbs_inline: enabled

# @rbs module-self Class
module Riffer::Registrable
  # @rbs @identifier_registry: Hash[String, Class]?
  # @rbs @explicit_registrations: Hash[String, Class]?

  #--
  # @rbs identifier: String | Symbol
  # @rbs return: Class?
  def find(identifier)
    identifier_registry[identifier.to_s]
  end

  #--
  # @rbs return: Array[Class]
  def all
    identifier_registry.values
  end

  #--
  # @rbs klass: Class
  # @rbs return: void
  def register(klass)
    unless klass.superclass.equal?(self)
      raise Riffer::ArgumentError, "#{klass} must be a direct subclass of #{self} to register"
    end

    key = identifier_key(klass)
    raise Riffer::ArgumentError, "#{klass} must declare a non-blank identifier to register" if key.strip.empty?

    existing = identifier_registry[key]
    raise_duplicate_identifier!(key, existing, klass) if existing

    # Not synchronized: register during boot or from a single-threaded test,
    # before concurrent lookups begin.
    explicit_registrations[key] = klass
    @identifier_registry = nil
  end

  #--
  # @rbs klass: Class
  # @rbs return: void
  def unregister(klass)
    key, = explicit_registrations.find { |_key, registered| registered.equal?(klass) }
    return if key.nil?

    explicit_registrations.delete(key)
    @identifier_registry = nil
  end

  private

  #--
  # @rbs subclass: Class
  # @rbs return: void
  def inherited(subclass)
    super
    # +self+ is the direct superclass — the only registry the new subclass
    # joins — so busting self's memo is exactly sufficient.
    @identifier_registry = nil
  end

  #--
  # @rbs return: Hash[String, Class]
  def identifier_registry
    @identifier_registry ||= build_identifier_registry
  end

  #--
  # @rbs return: Hash[String, Class]
  def explicit_registrations
    @explicit_registrations ||= {}
  end

  #--
  # @rbs return: Hash[String, Class]
  def build_identifier_registry
    # Explicit entries skip +live?+ so an ephemeral class stays findable until
    # +unregister+, even once its name no longer resolves.
    subclasses.each_with_object(explicit_registrations.dup) do |subclass, acc|
      next unless live?(subclass)

      key = identifier_key(subclass)
      next if key.strip.empty?

      existing = acc[key]
      raise_duplicate_identifier!(key, existing, subclass) if existing && !existing.equal?(subclass)

      acc[key] = subclass
    end.freeze
  end

  #--
  # @rbs subclass: Class
  # @rbs return: bool
  def live?(subclass)
    # Class#subclasses keeps returning superseded generations of a reloaded or
    # stubbed class, so a subclass counts only while its own name still
    # resolves back to it. Anonymous classes are skipped even with an
    # identifier: the serializer synthesizes short-lived tool shells as
    # anonymous classes whose registration would flake with GC timing.
    real_name = Riffer::Helpers::Identifier.real_name(subclass)
    return false if real_name.nil?

    # Module#autoload? does not traverse a qualified path, so each segment is
    # resolved against its own owner: probing a pending autoload would trigger
    # the load, whose +inherited+ hook busts the memo this build is populating.
    root = Object #: Module
    resolved = real_name.split("::").reduce(root) do |owner, segment|
      return false if owner.autoload?(segment, false)

      owner.const_get(segment, false) #: Module
    end

    resolved.equal?(subclass)
  rescue NameError
    false
  end

  #--
  # @rbs klass: Class
  # @rbs return: String
  def identifier_key(klass)
    candidate = klass #: untyped
    candidate.identifier.to_s
  end

  #--
  # @rbs key: String
  # @rbs existing: Class
  # @rbs klass: Class
  # @rbs return: void
  def raise_duplicate_identifier!(key, existing, klass)
    raise Riffer::DuplicateIdentifierError,
          "Duplicate identifier #{key.inspect} for #{existing} and #{klass}"
  end
end
