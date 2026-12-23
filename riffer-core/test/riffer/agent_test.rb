# frozen_string_literal: true

require "test_helper"

describe Riffer::Agent do
  let(:agent_class) do
    stub_agent do
      identifier "test-agent"
      model "mock/riffer-1"
      instructions "You are a helpful assistant."
    end
  end

  describe ".identifier" do
    it "sets the identifier" do
      expect(agent_class.identifier).must_equal "test-agent"
    end

    it "defaults to snake_case class name when not set" do
      expect(Riffer::Agent.identifier).must_equal "riffer/agent"
    end
  end

  describe "#identifier" do
    it "returns the class identifier by default" do
      expect(agent_class.new.identifier).must_equal "test-agent"
    end

    it "prefers the instance config's identifier" do
      config = Riffer::Agent::Config.new(identifier: "restored-agent", model: "mock/riffer-1")

      expect(Riffer::Agent.new(config: config).identifier).must_equal "restored-agent"
    end

    it "falls back to the class identifier when the instance config has none" do
      config = Riffer::Agent::Config.new(model: "mock/riffer-1")

      expect(agent_class.new(config: config).identifier).must_equal "test-agent"
    end
  end

  describe ".model" do
    it "sets the model" do
      expect(agent_class.model).must_equal "mock/riffer-1"
    end
  end

  describe ".provider" do
    it "is nil when not set" do
      expect(agent_class.provider).must_be_nil
    end

    it "sets the provider" do
      provider = Riffer::Providers::Mock.new
      agent_class.provider(provider)

      expect(agent_class.provider).must_be_same_as provider
    end
  end

  describe "#provider" do
    let(:provider) { Riffer::Providers::Mock.new }

    it "is built from the model prefix when none is set" do
      expect(agent_class.new.provider).must_be_instance_of Riffer::Providers::Mock
    end

    it "is the instance set on the class" do
      agent_class.provider(provider)

      expect(agent_class.new.provider).must_be_same_as provider
    end

    it "is inherited by a subclass" do
      agent_class.provider(provider)

      expect(stub_agent("InheritingAgent", base: agent_class).new.provider).must_be_same_as provider
    end

    it "resolves a Proc with the agent's context" do
      agent_class.provider ->(context) { context[:tenant_provider] }

      expect(agent_class.new(context: { tenant_provider: provider }).provider).must_be_same_as provider
    end

    it "raises when the Proc doesn't return a provider" do
      agent_class.provider -> {}
      error = expect { agent_class.new }.must_raise(Riffer::ArgumentError)

      expect(error.message).must_equal "provider must resolve to a Riffer::Providers::Base instance, got NilClass"
    end

    it "takes the names from the model string, even for an unregistered prefix" do
      agent_class.model("acme/riffer-1")
      agent = agent_class.new(provider: provider)

      expect(agent.provider_name).must_equal "acme"
      expect(agent.model_name).must_equal "riffer-1"
    end

    it "answers through the provider given to the constructor" do
      provider.stub_response("Hello from the tenant's account")
      agent = agent_class.new(provider: provider)

      expect(agent.generate("Hi").content).must_equal "Hello from the tenant's account"
    end

    it "prefers the constructor's provider without changing the class" do
      class_provider = Riffer::Providers::Mock.new
      agent_class.provider(class_provider)
      agent = agent_class.new(provider: provider)

      expect(agent.provider).must_be_same_as provider
      expect(agent.config.provider).must_be_same_as provider
      expect(agent_class.provider).must_be_same_as class_provider
    end

    it "prefers the constructor's provider without changing the config: it was given" do
      config = Riffer::Agent::Config.new(model: "mock/riffer-1")
      agent = Riffer::Agent.new(config: config, provider: provider)

      expect(agent.provider).must_be_same_as provider
      expect(config.provider).must_be_nil
    end
  end

  describe ".instructions" do
    it "sets the instructions" do
      expect(agent_class.instructions).must_equal "You are a helpful assistant."
    end
  end

  describe ".model_options" do
    it "sets the model options" do
      agent_class.model_options(reasoning: "medium")

      expect(agent_class.model_options).must_equal({ reasoning: "medium" })
    end
  end

  describe ".max_steps" do
    it "sets the value" do
      agent_class.max_steps(5)

      expect(agent_class.max_steps).must_equal 5
    end
  end

  describe ".reasoning" do
    it "sets the level" do
      agent_class.reasoning(:low)

      expect(agent_class.reasoning).must_equal :low
    end

    it "normalizes a String to a Symbol" do
      agent_class.reasoning("high")

      expect(agent_class.reasoning).must_equal :high
    end

    it "is unset by default" do
      expect(agent_class.reasoning).must_be_nil
    end

    it "raises for an unknown level" do
      error = expect { agent_class.reasoning(:extreme) }.must_raise Riffer::ArgumentError

      expect(error.message).must_equal "reasoning must be one of off, low, medium, high, xhigh, max, got :extreme"
    end

    it "is inherited by a subclass" do
      parent = stub_agent("ReasoningParentAgent") do
        model "mock/riffer-1"
        reasoning :medium
      end
      child = stub_agent("ReasoningChildAgent", base: parent) { reasoning :off }

      expect(child.reasoning).must_equal :off
      expect(parent.reasoning).must_equal :medium
      expect(stub_agent("ReasoningOtherChildAgent", base: parent).reasoning).must_equal :medium
    end
  end

  describe "#initialize" do
    it "seeds the session with the configured instruction system message" do
      agent = agent_class.new

      expect(agent.session.messages.map(&:role)).must_equal [:system]
      expect(agent.session.messages.first.content).must_equal "You are a helpful assistant."
    end

    it "leaves the session empty when no instructions or skills are configured" do
      bare = stub_agent("BareAgent") { model "mock/riffer-1" }.new

      expect(bare.session.messages).must_equal []
    end

    it "uses the provided session as-is when passed" do
      seeded = Riffer::Agent::Session.new(messages: [Riffer::Messages::User.new("Hi")])
      agent = agent_class.new(session: seeded)

      expect(agent.session).must_be_same_as seeded
      expect(agent.session.messages.map(&:role)).must_equal [:user]
    end

    it "initializes with nil token_usage" do
      agent = agent_class.new

      expect(agent.context.token_usage).must_be_nil
    end

    it "does not mutate a caller-supplied context Hash" do
      shared = { tenant: "alpha" }
      agent_class.new(context: shared).generate("hi")

      expect(shared).must_equal({ tenant: "alpha" })
    end

    it "isolates context between agents constructed with the same Hash" do
      shared = { tenant: "alpha" }
      first = agent_class.new(context: shared)
      second = agent_class.new(context: shared)
      first.generate("hi")

      expect(second.context[:token_usage]).must_be_nil
    end

    describe "with invalid model format" do
      let(:invalid_agent_class) do
        stub_agent("InvalidAgent") do
          model "invalid-format"
        end
      end

      it "raises error for missing provider or model name" do
        error = expect { invalid_agent_class.new }.must_raise(Riffer::ArgumentError)
        expect(error.message).must_match(/Invalid model string: invalid-format/)
      end
    end

    describe "with unregistered provider" do
      it "raises Riffer::ArgumentError at Agent.new" do
        klass = stub_agent("Agent") do
          model "nonexistent/gpt-4"
        end
        error = expect { klass.new }.must_raise(Riffer::ArgumentError)
        expect(error.message).must_match(/Provider not found: nonexistent/)
      end
    end

    describe "with dynamic instructions" do
      it "resolves the Proc at Agent.new and seeds the session" do
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
          instructions -> { "Dynamic instructions" }
        end

        agent = klass.new
        system_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::System) }

        expect(system_message.content).must_equal "Dynamic instructions"
      end

      it "passes context to the Proc" do
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
          instructions ->(context) { "You are assisting #{context[:name]}" }
        end

        agent = klass.new(context: { name: "Jane" })
        system_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::System) }

        expect(system_message.content).must_equal "You are assisting Jane"
      end

      it "passes an empty context Hash when not provided" do
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
          instructions ->(context) { context[:name].nil? ? "No name" : "With name #{context[:name]}" }
        end

        agent = klass.new
        system_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::System) }

        expect(system_message.content).must_equal "No name"
      end

      it "does not add a system message when the Proc returns nil" do
        returner = ->(_context) {}
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
          instructions returner
        end

        agent = klass.new
        system_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::System) }

        expect(system_message).must_be_nil
      end
    end
  end

  describe ".config" do
    it "returns a Riffer::Agent::Config" do
      klass = stub_agent("Agent") { model "mock/riffer-1" }

      expect(klass.config).must_be_instance_of Riffer::Agent::Config
    end

    it "returns the same instance across multiple reads on one class" do
      klass = stub_agent("Agent") { model "mock/riffer-1" }

      expect(klass.config).must_be_same_as klass.config
    end

    it "is independent between sibling subclasses" do
      sibling_a = stub_agent("SiblingAAgent") do
        model "mock/riffer-1"
        max_steps 3
      end
      sibling_b = stub_agent("SiblingBAgent") do
        model "mock/riffer-1"
        max_steps 7
      end

      expect(sibling_a.config).wont_be_same_as sibling_b.config
      expect(sibling_a.config.max_steps).must_equal 3
      expect(sibling_b.config.max_steps).must_equal 7
    end

    it "is independent between parent and child subclasses" do
      parent = stub_agent("ParentAgent") do
        model "mock/riffer-1"
        max_steps 3
      end
      child = stub_agent("ChildAgent", base: parent)

      expect(child.config).wont_be_same_as parent.config
      expect(child.config.max_steps).must_equal 3
    end

    it "lets a subclass override an inherited setting without touching the parent" do
      parent = stub_agent("OverrideParentAgent") do
        model "mock/riffer-1"
        max_steps 3
      end
      child = stub_agent("OverrideChildAgent", base: parent) { max_steps 9 }

      expect(child.config.max_steps).must_equal 9
      expect(parent.config.max_steps).must_equal 3
    end

    it "inherits through more than one level" do
      grandparent = stub_agent("GrandparentAgent") do
        model "mock/riffer-1"
        instructions "You are inherited."
      end
      parent = stub_agent("MiddleAgent", base: grandparent)
      child = stub_agent("GrandchildAgent", base: parent)

      expect(child.config.instructions).must_equal "You are inherited."
    end

    # Subclassed directly rather than through stub_agent, which assigns an
    # identifier of its own and would hide a copied one.
    it "does not copy the identifier, leaving a subclass to derive its own" do
      parent = stub_agent("IdentityParentAgent") { model "mock/riffer-1" }

      expect(Class.new(parent).config.identifier).must_be_nil
    end

    it "inherits a declared tool_runtime" do
      parent = stub_agent("RuntimeParentAgent") do
        model "mock/riffer-1"
        tool_runtime Riffer::Tools::Runtime::Inline
      end
      child = stub_agent("RuntimeChildAgent", base: parent)

      expect(child.config.tool_runtime).must_equal Riffer::Tools::Runtime::Inline
    end

    it "falls back to the global runtime when the parent declared none" do
      parent = stub_agent("NoRuntimeParentAgent") { model "mock/riffer-1" }
      child = stub_agent("NoRuntimeChildAgent", base: parent)

      expect(child.config.tool_runtime).must_be_same_as Riffer.config.tool_runtime
    end

    it "follows a change to the global runtime when none was declared" do
      agent = stub_agent("LateGlobalAgent") { model "mock/riffer-1" }
      replacement = Riffer::Tools::Runtime::Inline.new
      original = Riffer.config.tool_runtime

      begin
        Riffer.config.tool_runtime = replacement

        expect(agent.config.tool_runtime).must_be_same_as replacement
      ensure
        Riffer.config.tool_runtime = original
      end
    end

    it "does not let a subclass append to the parent's guardrails" do
      parent = stub_agent("GuardrailParentAgent") { model "mock/riffer-1" }
      guardrail_class = Class.new(Riffer::Guardrail)
      child = stub_agent("GuardrailChildAgent", base: parent) do
        guardrail :before, with: guardrail_class
      end

      expect(child.guardrails_for(:before).length).must_equal 1
      expect(parent.guardrails_for(:before)).must_be_empty
    end

    it "does not let a mutation of a subclass's tool list reach the parent" do
      first_tool = stub_tool("FirstInheritedTool")
      second_tool = stub_tool("SecondInheritedTool")
      parent = stub_agent("ToolsParentAgent") do
        model "mock/riffer-1"
        uses_tools [first_tool]
      end
      child = stub_agent("ToolsChildAgent", base: parent)

      child.config.tools_config << second_tool

      expect(child.config.tools_config).must_equal [first_tool, second_tool]
      expect(parent.config.tools_config).must_equal [first_tool]
    end

    # A Proc has nothing to alias, and duplicating it would only allocate.
    it "shares a Proc tool list rather than duplicating it" do
      resolver = ->(_context) { [] }
      parent = stub_agent("ProcToolsParentAgent") do
        model "mock/riffer-1"
        uses_tools resolver
      end
      child = stub_agent("ProcToolsChildAgent", base: parent)

      expect(child.config.tools_config).must_be_same_as resolver
    end

    it "does not let a subclass's added schema field reach the parent" do
      parent = stub_agent("SchemaParentAgent") do
        model "mock/riffer-1"
        structured_output { required :verdict, :string }
      end
      child = stub_agent("SchemaChildAgent", base: parent)

      child.config.structured_output.required(:confidence, :number)

      expect(child.config.structured_output.parameters.map(&:name)).must_equal %i[verdict confidence]
      expect(parent.config.structured_output.parameters.map(&:name)).must_equal %i[verdict]
    end

    # Param#nested_params is a Params of its own, so the copy has to follow it.
    it "does not let a subclass's nested schema field reach the parent" do
      parent = stub_agent("NestedSchemaParentAgent") do
        model "mock/riffer-1"
        structured_output do
          required :claim, :object do
            required :id, :string
          end
        end
      end
      child = stub_agent("NestedSchemaChildAgent", base: parent)

      child.config.structured_output.parameters.first.nested_params.required(:amount, :number)

      child_nested = child.config.structured_output.parameters.first.nested_params
      parent_nested = parent.config.structured_output.parameters.first.nested_params

      expect(child_nested.parameters.map(&:name)).must_equal %i[id amount]
      expect(parent_nested.parameters.map(&:name)).must_equal %i[id]
    end

    it "does not let a subclass reach the options inside a parent's guardrail entry" do
      guardrail_class = Class.new(Riffer::Guardrail)
      parent = stub_agent("GuardrailOptionsParentAgent") do
        model "mock/riffer-1"
        guardrail :before, with: guardrail_class, threshold: 1
      end
      child = stub_agent("GuardrailOptionsChildAgent", base: parent)

      child.config.guardrails_for(:before).first[:options][:threshold] = 99

      expect(child.config.guardrails_for(:before).first[:options][:threshold]).must_equal 99
      expect(parent.config.guardrails_for(:before).first[:options][:threshold]).must_equal 1
    end

    it "does not let a subclass reach a nested value in the parent's model options" do
      parent = stub_agent("ModelOptionsParentAgent") do
        model "mock/riffer-1"
        model_options({ thinking: { budget_tokens: 100 } })
      end
      child = stub_agent("ModelOptionsChildAgent", base: parent)

      child.config.model_options[:thinking][:budget_tokens] = 999

      expect(child.config.model_options[:thinking][:budget_tokens]).must_equal 999
      expect(parent.config.model_options[:thinking][:budget_tokens]).must_equal 100
    end

    it "gives a subclass its own skills config" do
      parent = stub_agent("SkillsParentAgent") do
        model "mock/riffer-1"
        skills { activate ["parent-skill"] }
      end
      child = stub_agent("SkillsChildAgent", base: parent)

      expect(child.config.skills_config).wont_be_same_as parent.config.skills_config
      expect(child.config.skills_config.activate).must_equal ["parent-skill"]
    end

    # Fails when a field is added to Config, so the new one gets a deliberate
    # copy-or-exclude decision rather than being dropped from every subclass.
    it "accounts for every field on Config" do
      known = %i[
        identifier model provider instructions model_options structured_output structured_output_strategy max_steps
        reasoning tools_config deferred_tools_config deferred_tools_strategy tool_runtime skills_config guardrails
      ]

      declared = Riffer::Agent::Config.instance_method(:initialize).parameters.map(&:last)

      expect(declared.sort).must_equal known.sort
    end
  end

  describe "Agent.new(config:)" do
    let(:explicit_config) do
      Riffer::Agent::Config.new(
        model: "mock/riffer-1",
        instructions: "You are explicit.",
        max_steps: 4,
      )
    end

    it "uses the explicit config when provided" do
      agent = Riffer::Agent.new(config: explicit_config)

      expect(agent.session.messages.first.content).must_equal "You are explicit."
    end

    it "ignores the class config when config: is passed" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        instructions "Ignore me."
        max_steps 99
      end
      agent = klass.new(config: explicit_config)

      expect(agent.session.messages.first.content).must_equal "You are explicit."
      expect(agent.instance_variable_get(:@config).max_steps).must_equal 4
    end

    it "falls back to self.class.config when config: is omitted" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        instructions "From class."
      end
      agent = klass.new

      expect(agent.instance_variable_get(:@config)).must_be_same_as klass.config
    end

    it "threads context: through Procs in the explicit config" do
      cfg = Riffer::Agent::Config.new(
        model: "mock/riffer-1",
        instructions: ->(ctx) { "Hello #{ctx[:name]}" },
      )
      agent = Riffer::Agent.new(config: cfg, context: { name: "Jane" })

      expect(agent.session.messages.first.content).must_equal "Hello Jane"
    end

    it "uses an explicit config's model_options in the LLM call" do
      cfg = Riffer::Agent::Config.new(
        model: "mock/riffer-1",
        model_options: { temperature: 0.3 },
      )
      agent = Riffer::Agent.new(config: cfg)
      agent.generate("hi")

      expect(agent.provider.calls.last[:temperature]).must_equal 0.3
    end
  end

  describe ".structured_output" do
    it "stores Params instance" do
      params = Riffer::Params.new
      params.required(:sentiment, :string)
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
      end
      klass.structured_output(params)

      expect(klass.structured_output).must_equal params
    end

    it "stores Params from block DSL" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        structured_output do
          required :sentiment, :string, description: "The sentiment"
          optional :score, :number
        end
      end

      expect(klass.structured_output).must_be_instance_of Riffer::Params
      expect(klass.structured_output.parameters.size).must_equal 2
    end

    it "defaults to the native strategy" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        structured_output { required :sentiment, :string }
      end

      expect(klass.new.structured_output.prompted?).must_equal false
    end

    it "stores the strategy: keyword" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        structured_output(strategy: :prompted) { required :sentiment, :string }
      end

      expect(klass.config.structured_output_strategy).must_equal :prompted
      expect(klass.new.structured_output.prompted?).must_equal true
    end

    it "raises on an unknown strategy" do
      klass = stub_agent("Agent") { model "mock/riffer-1" }

      expect { klass.structured_output(strategy: :magic) }.must_raise(Riffer::ArgumentError)
    end

    it "is inherited by subclasses" do
      parent = stub_agent("PromptedParentAgent") do
        model "mock/riffer-1"
        structured_output(strategy: :prompted) { required :sentiment, :string }
      end
      child = stub_agent("PromptedChildAgent", base: parent)

      expect(child.config.structured_output_strategy).must_equal :prompted
    end
  end

  describe ".generate with files" do
    it "passes files to the agent" do
      result = agent_class.generate("Describe this", files: [{ data: "aGVsbG8=", media_type: "image/png" }])

      expect(result).must_be_instance_of Riffer::Agent::Response
    end
  end

  describe ".stream with files" do
    it "passes files to the agent" do
      result = agent_class.stream("Describe this", files: [{ data: "aGVsbG8=", media_type: "image/png" }])

      expect(result).must_be_instance_of Enumerator
    end
  end

  describe ".find" do
    it "is backed by the Registrable registry" do
      agent = stub_agent("FindableAgent")

      expect(Riffer::Agent.find("findable_agent")).must_equal agent
      expect(Riffer::Agent.find("no-such-agent")).must_be_nil
    end
  end

  describe ".generate" do
    it "returns a Response object" do
      result = agent_class.generate("Hello")

      expect(result).must_be_instance_of Riffer::Agent::Response
    end

    it "passes context to tools" do
      context_tool = stub_tool("ClassGenerateContextTool") do
        description "Gets user info"
        params do
          required :field, :string
        end
        def call(context:, field:)
          text(context[field.to_sym] || "unknown")
        end
      end

      tool = context_tool
      received_context = nil
      custom_agent_class = stub_agent("CustomAgent") do
        model "mock/riffer-1"
        uses_tools lambda { |context|
          received_context = context
          [tool]
        }
      end

      custom_agent_class.generate("Hello", context: { user_name: "Bob" })

      expect(received_context[:user_name]).must_equal "Bob"
    end
  end

  describe ".stream" do
    it "returns an enumerator" do
      result = agent_class.stream("Hello")

      expect(result).must_be_instance_of Enumerator
    end

    it "yields stream events" do
      events = agent_class.stream("Hello").to_a

      expect(events).wont_be_empty
    end

    it "passes context to tools" do
      context_tool = stub_tool("ClassStreamContextTool") do
        description "Gets user info"
        params do
          required :field, :string
        end
        def call(context:, field:)
          text(context[field.to_sym] || "unknown")
        end
      end

      tool = context_tool
      received_context = nil
      custom_agent_class = stub_agent("CustomAgent") do
        model "mock/riffer-1"
        uses_tools lambda { |context|
          received_context = context
          [tool]
        }
      end

      custom_agent_class.stream("Hello", context: { user_id: "42" }).each { |_| }

      expect(received_context[:user_id]).must_equal "42"
    end
  end

  describe ".uses_tools" do
    let(:weather_tool_class) do
      stub_tool("WeatherTool") do
        description "Gets the weather"

        params do
          required :city, :string
        end

        def call(context:, city:)
          text("Weather in #{city}: 20 degrees")
        end
      end
    end

    let(:agent_with_tools_class) do
      tool_class = weather_tool_class
      stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [tool_class]
      end
    end

    it "returns nil when not set" do
      expect(agent_class.uses_tools).must_be_nil
    end

    it "sets the tools array" do
      expect(agent_with_tools_class.uses_tools).must_equal [weather_tool_class]
    end

    it "accepts a lambda" do
      tool_class = weather_tool_class
      agent = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools -> { [tool_class] }
      end

      expect(agent.uses_tools).must_be_instance_of Proc
    end
  end

  describe ".deferred_tools" do
    let(:list_events) { stub_tool("ListEvents") { description "Lists calendar events" } }
    let(:send_invoice) { stub_tool("SendInvoice") { description "Sends an invoice" } }
    let(:find_tools) { stub_tool("FindTools") { description "Finds more tools" } }
    # Anonymous, since the tool registry already holds the gateway under this identifier.
    let(:gateway_named_tool) do
      Class.new(Riffer::Tool) do
        identifier Riffer::Providers::DeferredToolGateway::Tool.name
        description "Shares the gateway's name"
      end
    end

    it "returns nil when not set" do
      expect(agent_class.deferred_tools).must_be_nil
    end

    it "resolves an Array into #deferred_tools" do
      tool = list_events
      loader = find_tools
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [loader]
        deferred_tools [tool]
      end

      expect(klass.new.deferred_tools).must_equal [tool]
    end

    it "resolves a Proc against the context" do
      tools = [list_events, send_invoice]
      loader = find_tools
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [loader]
        deferred_tools ->(context) { context[:billing] ? tools : tools.first(1) }
      end

      expect(klass.new(context: { billing: true }).deferred_tools).must_equal tools
      expect(klass.new.deferred_tools).must_equal [list_events]
    end

    it "is empty when not declared" do
      expect(agent_class.new.deferred_tools).must_equal []
    end

    it "exposes the resolved tools to tools as context.deferred_tools" do
      tool = list_events
      loader = find_tools
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [loader]
        deferred_tools [tool]
      end

      expect(klass.new.context.deferred_tools).must_equal [tool]
    end

    it "does not add deferred tools to #tools" do
      tool = list_events
      loader = find_tools
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [loader]
        deferred_tools [tool]
      end

      expect(klass.new.tools).must_equal [loader]
    end

    it "is inherited by subclasses without sharing the parent's list" do
      tool = list_events
      loader = find_tools
      parent = stub_agent("DeferredParentAgent") do
        model "mock/riffer-1"
        uses_tools [loader]
        deferred_tools [tool]
      end
      child = stub_agent("DeferredChildAgent", base: parent)
      child.deferred_tools << send_invoice

      expect([parent.new.deferred_tools, child.new.deferred_tools]).must_equal [[tool], [tool, send_invoice]]
    end

    it "raises when a tool is both loaded up front and deferred" do
      tool = list_events
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [tool]
        deferred_tools [tool]
      end

      err = expect { klass.new }.must_raise Riffer::InvalidToolsError
      expect(err.message).must_equal "Duplicate tool names: list_events"
    end

    it "validates each deferred tool" do
      bad_tool = stub_tool("BadDeferredTool")
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        deferred_tools [bad_tool]
      end

      err = expect { klass.new }.must_raise Riffer::InvalidToolsError
      expect(err.message).must_match(/must define a description/)
    end

    it "raises when the agent has no tool to load its deferred tools" do
      tool = list_events
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        deferred_tools [tool]
      end

      err = expect { klass.new }.must_raise Riffer::InvalidToolsError
      expect(err.message).must_equal "Deferred tools need a tool in uses_tools to load them: list_events"
    end

    it "raises with the gateway strategy when the agent has no tool to load its deferred tools" do
      tool = list_events
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        deferred_tools [tool], strategy: :gateway
      end

      expect { klass.new }.must_raise Riffer::InvalidToolsError
    end

    it "raises when the agent's only other tool is web search" do
      tool = list_events
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        model_options web_search: true
        deferred_tools [tool]
      end

      expect { klass.new }.must_raise Riffer::InvalidToolsError
    end

    it "allows a deferred tool with the gateway's name with the native strategy" do
      tool = gateway_named_tool
      loader = find_tools
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [loader]
        deferred_tools [tool]
      end

      expect(klass.new.deferred_tools).must_equal [tool]
    end

    it "defaults to the native strategy" do
      expect(agent_class.config.deferred_tools_strategy).must_equal :native
    end

    it "stores the strategy: keyword with an Array" do
      tool = list_events
      loader = find_tools
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [loader]
        deferred_tools [tool], strategy: :gateway
      end

      expect([klass.config.deferred_tools_strategy, klass.new.deferred_tools]).must_equal [:gateway, [tool]]
    end

    it "stores the strategy: keyword with a Proc" do
      tool = list_events
      loader = find_tools
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [loader]
        deferred_tools ->(_context) { [tool] }, strategy: :gateway
      end

      expect([klass.config.deferred_tools_strategy, klass.new.deferred_tools]).must_equal [:gateway, [tool]]
    end

    it "raises on an unknown strategy" do
      klass = stub_agent("Agent") { model "mock/riffer-1" }

      expect { klass.deferred_tools([list_events], strategy: :prompted) }.must_raise(Riffer::ArgumentError)
    end

    it "passes the strategy on to subclasses" do
      tool = list_events
      parent = stub_agent("GatewayParentAgent") do
        model "mock/riffer-1"
        deferred_tools [tool], strategy: :gateway
      end
      child = stub_agent("GatewayChildAgent", base: parent)

      expect(child.config.deferred_tools_strategy).must_equal :gateway
    end

    it "raises for a tool that shares the gateway's name with the gateway strategy" do
      deferred = list_events
      clash = gateway_named_tool
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [clash]
        deferred_tools [deferred], strategy: :gateway
      end

      err = expect { klass.new }.must_raise Riffer::InvalidToolsError
      expect(err.message).must_equal "Duplicate tool names: riffer_gateway"
    end

    describe "on a provider not wired for native deferred tools" do
      before do
        unwired = Class.new(Riffer::Providers::Mock) do
          private

          def build_request_params(request)
            reject_native_deferred_tools!(request.options)
            super
          end
        end
        Riffer::Providers::Repository.register(:no_deferred) { unwired }
      end

      after { Riffer::Providers::Repository.unregister(:no_deferred) }

      it "builds an agent with the native strategy" do
        tool = list_events
        loader = find_tools
        klass = stub_agent("Agent") do
          model "no_deferred/riffer-1"
          uses_tools [loader]
          deferred_tools [tool]
        end

        expect(klass.new.deferred_tools).must_equal [tool]
      end

      it "raises from generate with the native strategy, pointing at the gateway strategy" do
        tool = list_events
        loader = find_tools
        klass = stub_agent("Agent") do
          model "no_deferred/riffer-1"
          uses_tools [loader]
          deferred_tools [tool]
        end

        err = expect { klass.new.generate("hi") }.must_raise Riffer::ArgumentError
        expect(err.message).must_match(/use deferred_tools\(\.\.\., strategy: :gateway\)/)
      end

      it "generates with the gateway strategy" do
        tool = list_events
        loader = find_tools
        klass = stub_agent("Agent") do
          model "no_deferred/riffer-1"
          uses_tools [loader]
          deferred_tools [tool], strategy: :gateway
        end
        agent = klass.new
        agent.provider.stub_response("Done")

        expect(agent.generate("hi").content).must_equal "Done"
      end

      it "allows a tool with the gateway's name when the agent defers nothing" do
        tool = gateway_named_tool
        klass = stub_agent("Agent") do
          model "no_deferred/riffer-1"
          uses_tools [tool]
          deferred_tools [], strategy: :gateway
        end

        expect(klass.new.tools).must_equal [tool]
      end

      it "builds an agent that defers nothing" do
        klass = stub_agent("Agent") do
          model "no_deferred/riffer-1"
          deferred_tools []
        end

        expect(klass.new.deferred_tools).must_equal []
      end
    end
  end

  describe ".tool_runtime" do
    it "stores a tool_runtime class" do
      agent = stub_agent("Agent") do
        model "mock/riffer-1"
        tool_runtime Riffer::Tools::Runtime::Threaded
      end

      expect(agent.tool_runtime).must_equal Riffer::Tools::Runtime::Threaded
    end
  end

  describe "#tool_runtime" do
    def runtime_for(klass)
      agent = klass.new
      agent.tool_runtime
    end

    it "defaults to inline when no config" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
      end

      expect(runtime_for(klass)).must_be_instance_of Riffer::Tools::Runtime::Inline
    end

    it "resolves a ToolRuntime class to an instance" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        tool_runtime Riffer::Tools::Runtime::Threaded
      end

      expect(runtime_for(klass)).must_be_instance_of Riffer::Tools::Runtime::Threaded
    end

    it "uses global config as fallback" do
      original = Riffer.config.tool_runtime
      begin
        Riffer.config.tool_runtime = Riffer::Tools::Runtime::Threaded
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
        end

        expect(runtime_for(klass)).must_be_instance_of Riffer::Tools::Runtime::Threaded
      ensure
        Riffer.config.tool_runtime = original
      end
    end

    it "per-agent config overrides global config" do
      original = Riffer.config.tool_runtime
      begin
        Riffer.config.tool_runtime = Riffer::Tools::Runtime::Threaded
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
          tool_runtime Riffer::Tools::Runtime::Inline
        end

        expect(runtime_for(klass)).must_be_instance_of Riffer::Tools::Runtime::Inline
      ensure
        Riffer.config.tool_runtime = original
      end
    end

    it "resolves freshly per agent instance, threading context into the Proc" do
      received_contexts = []
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        tool_runtime lambda { |context|
          received_contexts << context
          Riffer::Tools::Runtime::Inline.new
        }
      end

      klass.new(context: { a: 1 }).tool_runtime
      klass.new(context: { b: 2 }).tool_runtime

      expect(received_contexts.map { |c| c[:a] || c[:b] }).must_equal [1, 2]
    end
  end

  describe ".guardrail" do
    let(:pass_guardrail_class) do
      Class.new(Riffer::Guardrail)
    end

    let(:block_guardrail_class) do
      Class.new(Riffer::Guardrail) do
        def process_input(_messages, context:)
          block("Input blocked")
        end

        def process_output(_response, messages:, context:)
          block("Output blocked")
        end
      end
    end

    it "registers before guardrails" do
      gr = pass_guardrail_class
      agent = stub_agent("Agent") do
        model "mock/riffer-1"
      end
      agent.guardrail(:before, with: gr)
      configs = agent.guardrails_for(:before)

      expect(configs.any? { |c| c[:class] == gr }).must_equal true
    end

    it "stores options in config" do
      gr = pass_guardrail_class
      agent = stub_agent("Agent") do
        model "mock/riffer-1"
      end
      agent.guardrail(:before, with: gr, foo: :bar)
      config = agent.guardrails_for(:before).first

      expect(config[:options]).must_equal({ foo: :bar })
    end
  end

  describe "#instruction_message" do
    it "returns a System message with instructions" do
      agent = agent_class.new

      expect(agent.instruction_message).must_be_instance_of Riffer::Messages::System
      expect(agent.instruction_message.content).must_equal "You are a helpful assistant."
    end

    it "returns nil when no instructions configured" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
      end

      expect(klass.new.instruction_message).must_be_nil
    end

    it "resolves dynamic instructions using the init context" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        instructions ->(context) { "Helping #{context[:name]}" }
      end
      agent = klass.new(context: { name: "Alice" })

      expect(agent.instruction_message.content).must_equal "Helping Alice"
    end

    it "returns nil when Proc returns nil" do
      returner = ->(_ctx) {}
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        instructions returner
      end

      expect(klass.new.instruction_message).must_be_nil
    end
  end

  describe "#skills_message" do
    it "returns nil when no skills configured" do
      agent = agent_class.new

      expect(agent.skills_message).must_be_nil
    end

    it "returns a System message when skills are configured" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        skills do
          backend Riffer::Skills::FilesystemBackend.new(SKILLS_FIXTURES_PATH)
        end
      end
      agent = klass.new

      expect(agent.skills_message).must_be_instance_of Riffer::Messages::System
      expect(agent.skills_message.content).must_include "Available Skills"
    end
  end

  describe "#tools validation" do
    it "raises when a tool is missing a description" do
      bad_tool = stub_tool("BadTool")

      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [bad_tool]
      end

      err = expect { klass.new }.must_raise Riffer::InvalidToolsError
      expect(err.message).must_match(/must define a description/)
    end

    it "raises when uses_tools lists a tool twice" do
      tool = stub_tool("Lookup") { description "Looks things up" }

      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [tool, tool]
      end

      err = expect { klass.new }.must_raise Riffer::InvalidToolsError
      expect(err.message).must_equal "Duplicate tool names: lookup"
    end

    it "gives each agent its own copy of the class's tools" do
      lookup = stub_tool("Lookup") { description "Looks things up" }
      search = stub_tool("Search") { description "Searches" }

      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [lookup]
      end

      agent = klass.new
      klass.uses_tools << search

      expect(agent.tools).must_equal [lookup]
      expect(klass.new.tools).must_equal [lookup, search]
    end
  end

  describe "seeded history repair" do
    it "strips orphaned tool exchanges and parentless tool results from a provided session" do
      tc = Riffer::Messages::Assistant::ToolCall.new(call_id: "c_orphan", name: "t", arguments: "{}")
      kept = [
        Riffer::Messages::User.new("hi"),
        Riffer::Messages::User.new("follow up"),
        Riffer::Messages::Assistant.new("ok"),
      ]
      seeded = Riffer::Agent::Session.new(
        messages: [
          kept[0],
          Riffer::Messages::Tool.new("ghost", tool_call_id: "c_missing", name: "t"),
          Riffer::Messages::Assistant.new("", tool_calls: [tc]),
          kept[1],
          kept[2],
        ],
      )

      agent = stub_agent("CustomAgent") { model "mock/riffer-1" }.new(session: seeded)

      expect(agent.session.messages).must_equal kept
    end

    it "preserves a pending tool_use on the resume boundary" do
      tc = Riffer::Messages::Assistant::ToolCall.new(call_id: "c_pending", name: "pending_seed_tool", arguments: "{}")
      seeded = Riffer::Agent::Session.new(
        messages: [
          Riffer::Messages::User.new("Call tool"),
          Riffer::Messages::Assistant.new("", tool_calls: [tc]),
        ],
      )
      tool = stub_tool("PendingSeedTool") do
        description "Pending tool"
        def call(context:)
          text("done")
        end
      end
      with_tools = stub_agent("WithTools") do
        model "mock/riffer-1"
        uses_tools [tool]
      end

      agent = with_tools.new(session: seeded)

      expect(agent.session.orphaned_tool_call_ids).must_equal ["c_pending"]

      agent.provider.stub_response("All done!")
      result = agent.generate
      tool_result = agent.session.messages.grep(Riffer::Messages::Tool).first #: Riffer::Messages::Tool

      expect(result.outcome.reason).must_equal :completed
      expect(tool_result.tool_call_id).must_equal "c_pending"
      expect(tool_result.content).must_equal "done"
    end
  end

  describe "a response the provider rejected" do
    let(:ran) { [] }
    let(:agent_class) do
      log = ran
      tool = stub_tool("SendEmail") do
        description "Send an email"
        define_method(:call) do |context:|
          log << :sent
          text("sent")
        end
      end
      stub_agent("RejectedResponseAgent") do
        model "mock/riffer-1"
        uses_tools [tool]
      end
    end
    let(:agent) { agent_class.new }

    def stub_tool_call(finish_reason)
      agent.provider.stub_response(
        "Sending.",
        tool_calls: [{ id: "c_1", name: "send_email", arguments: "{}" }],
        reasoning: [{ type: :text, text: "Think", signature: "sig", format: "mock-v1" }],
        finish_reason: finish_reason,
      )
    end

    %i[content_filter malformed_output].each do |finish_reason|
      it "ends the run without running its tool calls or saving it on #{finish_reason}" do
        stub_tool_call(finish_reason)

        response = agent.generate("Email Ada")

        expect(ran).must_be_empty
        expect(response.outcome.reason).must_equal finish_reason
        expect(response.steps).must_equal 1
        expect(agent.session.messages.map(&:role)).must_equal [:user]
      end

      it "ends a streamed run without running its tool calls or saving it on #{finish_reason}" do
        stub_tool_call(finish_reason)

        agent.stream("Email Ada").to_a

        expect(ran).must_be_empty
        expect(agent.session.messages.map(&:role)).must_equal [:user]
      end
    end

    it "is not saved without tool calls either" do
      agent.provider.stub_response("I can't", finish_reason: :content_filter)

      agent.generate("Email Ada")

      expect(agent.session.messages.map(&:role)).must_equal [:user]
    end

    it "returns its own text and reasoning rather than an earlier turn's" do
      agent.provider.stub_response("Hello!")
      agent.generate("Hi")
      stub_tool_call(:malformed_output)

      response = agent.generate("Email Ada")

      expect([response.content, response.reasoning.map(&:text)]).must_equal ["Sending.", ["Think"]]
    end

    it "is not passed to on_message" do
      seen = []
      agent.session.on_message { |message| seen << message }
      stub_tool_call(:malformed_output)

      agent.generate("Email Ada")

      expect(seen).must_be_empty
    end

    it "can be retried by running again without a prompt" do
      stub_tool_call(:malformed_output)
      agent.generate("Email Ada")
      agent.provider.stub_response("Done.")

      response = agent.generate

      expect(ran).must_be_empty
      expect([response.outcome.reason, response.content]).must_equal [:completed, "Done."]
    end

    it "keeps its outcome when a guardrail returns a message without a finish reason" do
      agent_class.guardrail :after, with: (Class.new(Riffer::Guardrail) do
        define_method(:process_output) do |_response, messages:, context:|
          transform(Riffer::Messages::Assistant.new("Edited"))
        end
      end)
      stub_tool_call(:malformed_output)

      response = agent.generate("Email Ada")

      expect([response.outcome.reason, response.content]).must_equal [:malformed_output, "Edited"]
    end

    it "still runs tool calls when the output hit the token limit" do
      stub_tool_call(:length)
      agent.provider.stub_response("Done.")

      agent.generate("Email Ada")

      expect(ran).must_equal [:sent]
    end
  end
end
