# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Skills::Config
  # @rbs @backend: (Riffer::Skills::Backend | Proc)?
  # @rbs @adapter: singleton(Riffer::Skills::Adapter)?
  # @rbs @activate: (Array[String] | Proc)?
  # @rbs @activate_tool: singleton(Riffer::Tool)?

  #--
  # @rbs return: void
  def initialize
    @backend = nil
    @adapter = nil
    @activate = nil
    @activate_tool = nil
  end

  #--
  # @rbs value: (Riffer::Skills::Backend | Proc)?
  # @rbs return: (Riffer::Skills::Backend | Proc)?
  def backend(value = nil)
    return @backend if value.nil?

    @backend = value
  end

  #--
  # @rbs value: singleton(Riffer::Skills::Adapter)?
  # @rbs return: singleton(Riffer::Skills::Adapter)?
  def adapter(value = nil)
    return @adapter if value.nil?

    @adapter = value
  end

  #--
  # @rbs value: (Array[String] | Proc)?
  # @rbs return: (Array[String] | Proc)?
  def activate(value = nil)
    return @activate if value.nil?

    @activate = value
  end

  #--
  # @rbs value: singleton(Riffer::Tool)?
  # @rbs return: singleton(Riffer::Tool)?
  def activate_tool(value = nil)
    # No fallback to <tt>Riffer.config.skills.default_activate_tool</tt> here;
    # the agent applies it at resolution.
    return @activate_tool if value.nil?
    unless value.is_a?(Class) && value < Riffer::Tool
      raise Riffer::ArgumentError, "activate_tool must be a Riffer::Tool subclass"
    end

    @activate_tool = value
  end

  private

  #--
  # @rbs source: Riffer::Skills::Config
  # @rbs return: void
  def initialize_copy(source)
    super
    # A shallow copy would share the activation list, so activating a skill on
    # either config would reach the other.
    @activate = Riffer::Helpers::DeepDup.call(source.activate)
  end
end
