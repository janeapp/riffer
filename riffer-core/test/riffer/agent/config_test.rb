# frozen_string_literal: true

require "test_helper"

describe Riffer::Agent::Config do
  describe "defaults" do
    let(:config) { Riffer::Agent::Config.new }

    it "starts with identifier nil" do
      expect(config.identifier).must_be_nil
    end

    it "starts with model nil" do
      expect(config.model).must_be_nil
    end

    it "starts with provider nil" do
      expect(config.provider).must_be_nil
    end

    it "starts with instructions nil" do
      expect(config.instructions).must_be_nil
    end

    it "starts with model_options as empty hash" do
      expect(config.model_options).must_equal({})
    end

    it "starts with structured_output nil" do
      expect(config.structured_output).must_be_nil
    end

    it "starts with structured_output_strategy :native" do
      expect(config.structured_output_strategy).must_equal :native
    end

    it "starts with deferred_tools_strategy :native" do
      expect(config.deferred_tools_strategy).must_equal :native
    end

    it "starts with max_steps == Riffer::Agent::Config::DEFAULT_MAX_STEPS" do
      expect(config.max_steps).must_equal Riffer::Agent::Config::DEFAULT_MAX_STEPS
    end

    it "starts with reasoning nil" do
      expect(config.reasoning).must_be_nil
    end

    it "starts with tools_config nil" do
      expect(config.tools_config).must_be_nil
    end

    it "starts with tool_runtime defaulted to Riffer.config.tool_runtime" do
      expect(config.tool_runtime).must_be_same_as Riffer.config.tool_runtime
    end

    it "starts with skills_config nil" do
      expect(config.skills_config).must_be_nil
    end

    it "starts with guardrails {before: [], after: []}" do
      expect(config.guardrails).must_equal({ before: [], after: [] })
    end
  end

  describe "#identifier=" do
    it "coerces a non-String to a String" do
      config = Riffer::Agent::Config.new
      config.identifier = :test_agent

      expect(config.identifier).must_equal "test_agent"
    end

    it "passes nil through unchanged" do
      config = Riffer::Agent::Config.new(identifier: "set")
      config.identifier = nil

      expect(config.identifier).must_be_nil
    end
  end

  describe "#structured_output=" do
    it "accepts a Riffer::Params instance" do
      params = Riffer::Params.new
      config = Riffer::Agent::Config.new
      config.structured_output = params

      expect(config.structured_output).must_be_same_as params
    end

    it "accepts nil" do
      config = Riffer::Agent::Config.new
      config.structured_output = nil

      expect(config.structured_output).must_be_nil
    end

    it "raises on a non-Params, non-nil value" do
      config = Riffer::Agent::Config.new
      error = expect { config.structured_output = { sentiment: String } }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/structured_output must be a Riffer::Params/)
    end
  end

  describe "#structured_output_strategy=" do
    it "accepts :prompted" do
      config = Riffer::Agent::Config.new
      config.structured_output_strategy = :prompted

      expect(config.structured_output_strategy).must_equal :prompted
    end

    it "is carried by a copy" do
      config = Riffer::Agent::Config.new(structured_output_strategy: :prompted)

      expect(config.dup.structured_output_strategy).must_equal :prompted
    end

    it "raises on an unknown strategy" do
      config = Riffer::Agent::Config.new
      error = expect { config.structured_output_strategy = :tool }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/structured_output_strategy must be one of/)
    end

    it "raises on a String strategy" do
      config = Riffer::Agent::Config.new

      expect { config.structured_output_strategy = "prompted" }.must_raise(Riffer::ArgumentError)
    end
  end

  describe "#deferred_tools_strategy=" do
    it "accepts :gateway" do
      config = Riffer::Agent::Config.new
      config.deferred_tools_strategy = :gateway

      expect(config.deferred_tools_strategy).must_equal :gateway
    end

    it "is carried by a copy" do
      config = Riffer::Agent::Config.new(deferred_tools_strategy: :gateway)

      expect(config.dup.deferred_tools_strategy).must_equal :gateway
    end

    it "raises on an unknown strategy" do
      config = Riffer::Agent::Config.new
      error = expect { config.deferred_tools_strategy = :prompted }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_equal "deferred_tools_strategy must be one of [:native, :gateway], got :prompted"
    end

    it "raises on a String strategy" do
      config = Riffer::Agent::Config.new

      expect { config.deferred_tools_strategy = "gateway" }.must_raise(Riffer::ArgumentError)
    end
  end

  describe "#reasoning=" do
    it "accepts each level as a Symbol" do
      config = Riffer::Agent::Config.new

      Riffer::Agent::Config::REASONING_LEVELS.each do |level|
        config.reasoning = level

        expect(config.reasoning).must_equal level
      end
    end

    it "normalizes a String to a Symbol" do
      config = Riffer::Agent::Config.new
      config.reasoning = "medium"

      expect(config.reasoning).must_equal :medium
    end

    it "accepts nil to unset" do
      config = Riffer::Agent::Config.new(reasoning: :low)
      config.reasoning = nil

      expect(config.reasoning).must_be_nil
    end

    it "raises on an unknown level" do
      config = Riffer::Agent::Config.new
      error = expect { config.reasoning = "minimal" }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_equal 'reasoning must be one of off, low, medium, high, xhigh, max, got "minimal"'
    end

    it "raises on a non-String, non-Symbol value" do
      config = Riffer::Agent::Config.new
      error = expect { config.reasoning = 1024 }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/reasoning must be one of/)
    end
  end

  describe "#model=" do
    it "accepts a non-empty String" do
      config = Riffer::Agent::Config.new
      config.model = "mock/riffer-1"

      expect(config.model).must_equal "mock/riffer-1"
    end

    it "accepts a Proc" do
      proc_value = -> { "mock/riffer-1" }
      config = Riffer::Agent::Config.new
      config.model = proc_value

      expect(config.model).must_be_same_as proc_value
    end

    it "raises on non-String non-Proc" do
      config = Riffer::Agent::Config.new
      error = expect { config.model = 123 }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/model must be a String/)
    end

    it "raises on empty String" do
      config = Riffer::Agent::Config.new
      error = expect { config.model = "   " }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/model cannot be empty/)
    end
  end

  describe "#provider=" do
    let(:config) { Riffer::Agent::Config.new }

    it "accepts a provider instance" do
      provider = Riffer::Providers::Mock.new
      config.provider = provider

      expect(config.provider).must_be_same_as provider
    end

    it "accepts a Proc" do
      proc_value = -> { Riffer::Providers::Mock.new }
      config.provider = proc_value

      expect(config.provider).must_be_same_as proc_value
    end

    it "accepts nil" do
      config.provider = Riffer::Providers::Mock.new
      config.provider = nil

      expect(config.provider).must_be_nil
    end

    it "raises on a provider class" do
      error = expect { config.provider = Riffer::Providers::Mock }.must_raise(Riffer::ArgumentError)

      expect(error.message).must_equal "provider must be a Riffer::Providers::Base instance or a Proc"
    end
  end

  describe "#instructions=" do
    it "accepts a non-empty String" do
      config = Riffer::Agent::Config.new
      config.instructions = "Be helpful."

      expect(config.instructions).must_equal "Be helpful."
    end

    it "accepts a Proc" do
      proc_value = -> { "Be helpful." }
      config = Riffer::Agent::Config.new
      config.instructions = proc_value

      expect(config.instructions).must_be_same_as proc_value
    end

    it "raises on non-String non-Proc" do
      config = Riffer::Agent::Config.new
      error = expect { config.instructions = 123 }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/instructions must be a String/)
    end

    it "raises on empty String" do
      config = Riffer::Agent::Config.new
      error = expect { config.instructions = "   " }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/instructions cannot be empty/)
    end
  end

  describe "#initialize validation" do
    it "raises when model: kwarg is a non-String non-Proc" do
      error = expect { Riffer::Agent::Config.new(model: 123) }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/model must be a String/)
    end

    it "normalizes the reasoning: kwarg" do
      expect(Riffer::Agent::Config.new(reasoning: "off").reasoning).must_equal :off
    end

    it "raises when reasoning: kwarg is unknown" do
      error = expect { Riffer::Agent::Config.new(reasoning: :extreme) }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/reasoning must be one of/)
    end

    it "raises when instructions: kwarg is empty" do
      error = expect { Riffer::Agent::Config.new(instructions: "  ") }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/instructions cannot be empty/)
    end
  end

  describe "#tool_runtime=" do
    it "stores a ToolRuntime subclass as-is" do
      config = Riffer::Agent::Config.new
      config.tool_runtime = Riffer::Tools::Runtime::Threaded

      expect(config.tool_runtime).must_equal Riffer::Tools::Runtime::Threaded
    end

    it "stores a ToolRuntime instance as-is" do
      runtime = Riffer::Tools::Runtime::Threaded.new
      config = Riffer::Agent::Config.new
      config.tool_runtime = runtime

      expect(config.tool_runtime).must_be_same_as runtime
    end

    it "stores a Proc as-is" do
      proc_value = ->(_) { Riffer::Tools::Runtime::Inline.new }
      config = Riffer::Agent::Config.new
      config.tool_runtime = proc_value

      expect(config.tool_runtime).must_be_same_as proc_value
    end

    it "raises on invalid values" do
      config = Riffer::Agent::Config.new
      error = expect { config.tool_runtime = "invalid" }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/tool_runtime must be a Riffer::Tools::Runtime subclass, instance, or a Proc/)
    end
  end

  describe "#initialize with tool_runtime:" do
    it "uses the explicit value when passed" do
      runtime = Riffer::Tools::Runtime::Threaded.new
      config = Riffer::Agent::Config.new(tool_runtime: runtime)

      expect(config.tool_runtime).must_be_same_as runtime
    end

    it "snapshots Riffer.config.tool_runtime when omitted" do
      original = Riffer.config.tool_runtime
      begin
        threaded = Riffer::Tools::Runtime::Threaded.new
        Riffer.config.tool_runtime = threaded

        expect(Riffer::Agent::Config.new.tool_runtime).must_be_same_as threaded
      ensure
        Riffer.config.tool_runtime = original
      end
    end
  end

  describe "#add_guardrail" do
    let(:guardrail_class) { Class.new(Riffer::Guardrail) }

    it ":before appends to guardrails[:before] only" do
      config = Riffer::Agent::Config.new
      config.add_guardrail(:before, klass: guardrail_class)

      expect(config.guardrails_for(:before).length).must_equal 1
      expect(config.guardrails_for(:after)).must_equal []
    end

    it ":after appends to guardrails[:after] only" do
      config = Riffer::Agent::Config.new
      config.add_guardrail(:after, klass: guardrail_class)

      expect(config.guardrails_for(:before)).must_equal []
      expect(config.guardrails_for(:after).length).must_equal 1
    end

    it ":around appends to both" do
      config = Riffer::Agent::Config.new
      config.add_guardrail(:around, klass: guardrail_class)

      expect(config.guardrails_for(:before).length).must_equal 1
      expect(config.guardrails_for(:after).length).must_equal 1
    end

    it "carries options through" do
      config = Riffer::Agent::Config.new
      config.add_guardrail(:before, klass: guardrail_class, options: { threshold: 0.5 })

      expect(config.guardrails_for(:before).first).must_equal({ class: guardrail_class, options: { threshold: 0.5 } })
    end

    it "raises on an invalid phase" do
      config = Riffer::Agent::Config.new
      error = expect { config.add_guardrail(:nope, klass: guardrail_class) }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/Invalid guardrail phase/)
    end

    it "raises when klass is not a Guardrail subclass" do
      config = Riffer::Agent::Config.new
      error = expect { config.add_guardrail(:before, klass: String) }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/must be a Riffer::Guardrail subclass/)
    end

    describe ":after_files_download" do
      it "appends to guardrails[:after_files_download] only" do
        config = Riffer::Agent::Config.new
        config.add_guardrail(:after_files_download, klass: guardrail_class)

        expect(config.guardrails_for(:after_files_download).length).must_equal 1
        expect(config.guardrails_for(:before)).must_equal []
        expect(config.guardrails_for(:after)).must_equal []
      end

      it "is left out of :around" do
        config = Riffer::Agent::Config.new
        config.add_guardrail(:around, klass: guardrail_class)

        expect(config.guardrails_for(:after_files_download)).must_equal []
      end
    end
  end

  describe "#guardrails_for" do
    it "returns [] for an unknown phase" do
      expect(Riffer::Agent::Config.new.guardrails_for(:unknown)).must_equal []
    end
  end

  # Asserts the invariant rather than enumerating fields, so a field or
  # collaborator added later is covered without anyone remembering to.
  describe "#dup isolation" do
    let(:populated) do
      config = Riffer::Agent::Config.new(
        identifier: "populated",
        model: "mock/riffer-1",
        instructions: "You are populated.",
        model_options: { thinking: { budget_tokens: 100 }, stop: ["halt"] },
        structured_output_strategy: :prompted,
        max_steps: 4,
        tools_config: [Riffer::Tool],
        deferred_tools_config: [Riffer::Tool],
        deferred_tools_strategy: :gateway,
        tool_runtime: Riffer::Tools::Runtime::Inline,
      )
      config.add_guardrail(:before, klass: Riffer::Guardrail, options: { threshold: 1 })
      config.skills_config = Riffer::Skills::Config.new.tap { |sc| sc.activate(["a-skill"]) }
      config.add_guardrail(:around, klass: Riffer::Guardrail, options: { phase: :both })
      config.structured_output = Riffer::Params.new.tap do |params|
        params.required(:claim, :object) { required :id, :string }
        params.optional(:status, :string, enum: %w[open closed], default: { note: ["seen"] })
      end
      config
    end

    it "shares no mutable collection with its copy" do
      shared = shared_mutable_paths(populated, populated.dup)

      expect(shared).must_equal []
    end

    # An +:around+ guardrail is one registration listed under two phases;
    # rebuilding each occurrence separately would silently make it two.
    it "keeps a reference shared within the config shared within the copy" do
      copy = populated.dup

      expect(copy.guardrails_for(:before).last).must_be_same_as copy.guardrails_for(:after).last
    end
  end

  private

  # Frozen collections are exempt since sharing them is safe. Recursion
  # continues through a shared object so an uncopied collaborator is caught too.
  def shared_mutable_paths(original, copy, path = "config", seen = {}.compare_by_identity, found = [])
    return found if original.nil? || original.is_a?(Module) || original.is_a?(Proc)
    return found if seen.key?(original)

    seen[original] = true
    collection = original.is_a?(Hash) || original.is_a?(Array)
    found << path if collection && !original.frozen? && original.equal?(copy)

    case original
    when Hash
      original.each_key { |key| shared_mutable_paths(original[key], copy[key], "#{path}[#{key}]", seen, found) }
    when Array
      original.each_index { |i| shared_mutable_paths(original[i], copy[i], "#{path}[#{i}]", seen, found) }
    else
      original.instance_variables.each do |ivar|
        shared_mutable_paths(
          original.instance_variable_get(ivar),
          copy.instance_variable_get(ivar),
          "#{path}.#{ivar}", seen, found,
        )
      end
    end

    found
  end
end
