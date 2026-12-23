# frozen_string_literal: true

require "test_helper"

class SerializerWeatherTool < Riffer::Tool
  description "Look up the weather"
  params do
    required :city, :string, description: "the city"
  end

  def call(context:, city:)
    text("sunny in #{city}")
  end
end

class SerializerForecastTool < Riffer::Tool
  description "Look up the forecast"

  def call(context:)
    text("rain tomorrow")
  end
end

describe Riffer::Agent::Serializer do
  def build_agent_class(&block)
    stub_agent("Support") do
      model "mock/riffer-1"
      instructions "You are helpful."
      instance_eval(&block) if block
    end
  end

  def build_deferring_agent_class(strategy: :native)
    build_agent_class do
      uses_tools [SerializerWeatherTool]
      deferred_tools [SerializerForecastTool], strategy: strategy
    end
  end

  describe ".to_h" do
    it "snapshots the core data fields" do
      dict = build_agent_class.new.to_h

      expect(dict[:schema_version]).must_equal Riffer::Agent::Serializer::SCHEMA_VERSION
      expect(dict[:identifier]).must_equal "support"
      expect(dict[:model]).must_equal "mock/riffer-1"
      expect(dict[:instructions]).must_equal "You are helpful."
    end

    it "resolves Proc-based model and instructions to strings" do
      klass = stub_agent("Dyn") do
        model -> { "mock/riffer-1" }
        instructions ->(context) { "Hi #{context[:name]}" }
      end
      dict = klass.new(context: { name: "Sam" }).to_h

      expect(dict[:model]).must_equal "mock/riffer-1"
      expect(dict[:instructions]).must_equal "Hi Sam"
    end

    it "carries model options on the wire" do
      klass = build_agent_class do
        model_options temperature: 0.2
      end
      dict = klass.new.to_h

      expect(dict[:model_options]).must_equal({ temperature: 0.2 })
    end

    it "carries structured output as JSON Schema" do
      klass = build_agent_class do
        structured_output do
          required :answer, :string
          optional :score, :number, default: 0.0
        end
      end
      dict = klass.new.to_h

      expect(dict[:structured_output][:type]).must_equal "object"
      expect(dict[:structured_output][:properties]["score"][:default]).must_equal 0.0
    end

    it "carries the structured output strategy" do
      klass = build_agent_class do
        structured_output(strategy: :prompted) { required :answer, :string }
      end

      expect(klass.new.to_h[:structured_output_strategy]).must_equal :prompted
    end

    it "emits nil structured output when none is configured" do
      expect(build_agent_class.new.to_h[:structured_output]).must_be_nil
    end

    it "emits tools as descriptors" do
      klass = build_agent_class { uses_tools [SerializerWeatherTool] }
      descriptor = klass.new.to_h[:tools].first

      expect(descriptor[:name]).must_equal "serializer_weather_tool"
      expect(descriptor[:description]).must_equal "Look up the weather"
      expect(descriptor[:parameters_schema][:type]).must_equal "object"
      expect(descriptor[:timeout]).must_equal 10
    end

    it "emits deferred tools as descriptors" do
      klass = build_deferring_agent_class

      expect(klass.new.to_h[:deferred_tools].map { |d| d[:name] }).must_equal ["serializer_forecast_tool"]
    end

    it "carries the deferred tools strategy" do
      klass = build_deferring_agent_class(strategy: :gateway)

      expect(klass.new.to_h[:deferred_tools_strategy]).must_equal :gateway
    end

    it "emits an empty deferred_tools list when the agent has none" do
      expect(build_agent_class.new.to_h[:deferred_tools]).must_equal []
    end

    it "carries the reasoning level on the wire" do
      dict = build_agent_class { reasoning :high }.new.to_h

      expect(dict[:reasoning]).must_equal :high
    end

    it "emits nil reasoning when none is configured" do
      expect(build_agent_class.new.to_h[:reasoning]).must_be_nil
    end

    it "encodes unlimited max_steps as -1 on the wire" do
      klass = build_agent_class { max_steps nil }

      expect(klass.new.to_h[:max_steps]).must_equal(-1)
    end

    it "carries no tool_runtime, Procs, or class references" do
      dict = build_agent_class { uses_tools [SerializerWeatherTool] }.new.to_h

      refute_includes dict.keys, :tool_runtime
      expect(dict.values.none?(Proc)).must_equal true
    end
  end

  describe ".from_h" do
    it "rebuilds a runnable tool-less agent" do
      dict = build_agent_class.new.to_h
      agent = Riffer::Agent.from_h(dict, context: nil)

      expect(agent).must_be_instance_of Riffer::Agent
      expect(agent.config.identifier).must_equal "support"
      expect(agent.model_name).must_equal "riffer-1"
    end

    it "defaults context to empty when omitted" do
      dict = build_agent_class.new.to_h

      expect(Riffer::Agent.from_h(dict)).must_be_instance_of Riffer::Agent
    end

    it "round-trips through JSON with symbolized keys" do
      dict = build_agent_class { uses_tools [SerializerWeatherTool] }.new.to_h
      wire = JSON.parse(JSON.generate(dict), symbolize_names: true)
      agent = Riffer::Agent.from_h(wire, context: nil)

      expect(agent.tools.map(&:name)).must_equal ["serializer_weather_tool"]
    end

    it "round-trips deferred tools through JSON" do
      dict = build_deferring_agent_class.new.to_h
      agent = Riffer::Agent.from_json(JSON.generate(dict))

      expect([agent.tools.map(&:name), agent.deferred_tools.map(&:name)]).
        must_equal [["serializer_weather_tool"], ["serializer_forecast_tool"]]
    end

    it "round-trips the gateway deferred tools strategy through JSON" do
      klass = build_deferring_agent_class(strategy: :gateway)
      agent = Riffer::Agent.from_json(klass.new.to_json)

      expect(agent.config.deferred_tools_strategy).must_equal :gateway
    end

    it "decodes a hash without a deferred tools strategy as native" do
      dict = build_deferring_agent_class(strategy: :gateway).new.to_h

      expect(Riffer::Agent.from_h(dict.except(:deferred_tools_strategy)).config.deferred_tools_strategy).
        must_equal :native
    end

    it "decodes a hash without deferred_tools as deferring nothing" do
      dict = build_agent_class.new.to_h.except(:deferred_tools)

      expect(Riffer::Agent.from_h(dict).deferred_tools).must_equal []
    end

    it "resolves deferred tools through the tool_resolver" do
      dict = build_deferring_agent_class.new.to_h
      tools = { "serializer_weather_tool" => SerializerWeatherTool,
                "serializer_forecast_tool" => SerializerForecastTool, }
      agent = Riffer::Agent.from_h(dict, tool_resolver: ->(descriptor) { tools.fetch(descriptor[:name]) })

      expect(agent.deferred_tools).must_equal [SerializerForecastTool]
    end

    it "raises InvalidToolsError for deferred tools without a tool to load them" do
      dict = build_deferring_agent_class.new.to_h.merge(tools: [])

      expect { Riffer::Agent.from_h(dict) }.must_raise Riffer::InvalidToolsError
    end

    it "round-trips the reasoning level through JSON" do
      dict = build_agent_class { reasoning :medium }.new.to_h
      wire = JSON.parse(JSON.generate(dict), symbolize_names: true)
      agent = Riffer::Agent.from_h(wire, context: nil)

      expect(wire[:reasoning]).must_equal "medium"
      expect(agent.config.reasoning).must_equal :medium
    end

    it "leaves reasoning unset when the hash has none" do
      dict = build_agent_class.new.to_h.except(:reasoning)

      expect(Riffer::Agent.from_h(dict, context: nil).config.reasoning).must_be_nil
    end

    it "reconstructs a validating structured output" do
      klass = build_agent_class do
        structured_output do
          required :answer, :string
          optional :score, :number, default: 0.0
        end
      end
      agent = Riffer::Agent.from_h(klass.new.to_h, context: nil)
      result = agent.structured_output.parse_and_validate('{"answer":"yes"}')

      expect(result.object).must_equal({ answer: "yes", score: 0.0 })
    end

    it "reconstructs a structured output with AnyOf through JSON" do
      klass = build_agent_class do
        structured_output do
          required :result, :any_of do
            variant { required :name, :string }
            variant { required :error_code, :string }
          end
        end
      end
      wire = JSON.parse(klass.new.to_json, symbolize_names: true)
      agent = Riffer::Agent.from_h(wire, context: nil)

      expect(agent.structured_output.parse_and_validate('{"result":{"error_code":"unsupported"}}').object).
        must_equal({ result: { error_code: "unsupported" } })
      expect(agent.structured_output.parse_and_validate('{"result":{"name":null}}').error).
        must_match(/result must match one of the variants/)
    end

    it "reconstructs a structured output with primitive AnyOf variants through JSON" do
      klass = build_agent_class do
        structured_output do
          required :quantity, :any_of do
            variant :integer
            variant :string, format: "date"
          end
        end
      end
      wire = JSON.parse(klass.new.to_json, symbolize_names: true)
      agent = Riffer::Agent.from_h(wire, context: nil)

      expect(agent.structured_output.parse_and_validate('{"quantity":12}').object).must_equal({ quantity: 12 })
      expect(agent.structured_output.parse_and_validate('{"quantity":"2026-11-03"}').object).
        must_equal({ quantity: "2026-11-03" })
      expect(agent.structured_output.parse_and_validate('{"quantity":"several"}').error).
        must_match(/quantity must match one of the variants: .*variant 2 \(must be a valid date\)/)
    end

    it "reconstructs a structured output with an array of enum values through JSON" do
      klass = build_agent_class do
        structured_output { required :tags, :array, of: :string, enum: %w[urgent billing] }
      end
      wire = JSON.parse(klass.new.to_json, symbolize_names: true)
      agent = Riffer::Agent.from_h(wire, context: nil)

      expect(agent.structured_output.parse_and_validate('{"tags":["billing"]}').object).
        must_equal({ tags: ["billing"] })
      expect(agent.structured_output.parse_and_validate('{"tags":["spam"]}').error).
        must_match(/tags\[0\] must be one of: urgent, billing/)
    end

    it "reconstructs a structured output with a format through JSON" do
      klass = build_agent_class do
        structured_output { required :born_on, :string, format: "date" }
      end
      wire = JSON.parse(klass.new.to_json, symbolize_names: true)
      agent = Riffer::Agent.from_h(wire, context: nil)

      expect(agent.structured_output.parse_and_validate('{"born_on":"1990-12-10"}').object).
        must_equal({ born_on: "1990-12-10" })
      expect(agent.structured_output.parse_and_validate('{"born_on":"soon"}').error).
        must_match(/born_on must be a valid date/)
    end

    it "reconstructs a structured output with an array of arrays through JSON" do
      klass = build_agent_class do
        structured_output { required :grid, :array, of: [:integer] }
      end
      wire = JSON.parse(klass.new.to_json, symbolize_names: true)
      agent = Riffer::Agent.from_h(wire, context: nil)

      expect(agent.structured_output.parse_and_validate('{"grid":[[1,2],[3]]}').object).
        must_equal({ grid: [[1, 2], [3]] })
      expect(agent.structured_output.parse_and_validate('{"grid":[[1,"2"]]}').error).
        must_match(/grid\[0\]\[1\] must be a integer/)
    end

    it "round-trips the prompted structured output strategy through JSON" do
      klass = build_agent_class do
        structured_output(strategy: :prompted) { required :answer, :string }
      end
      wire = JSON.parse(klass.new.to_json, symbolize_names: true)
      agent = Riffer::Agent.from_h(wire, context: nil)

      expect(agent.config.structured_output_strategy).must_equal :prompted
      expect(agent.structured_output.prompted?).must_equal true
    end

    it "decodes a hash without a strategy as native" do
      klass = build_agent_class { structured_output { required :answer, :string } }
      dict = klass.new.to_h.except(:structured_output_strategy)

      expect(Riffer::Agent.from_h(dict).structured_output.prompted?).must_equal false
    end

    it "ignores unrecognized keys" do
      dict = build_agent_class.new.to_h.merge(unknown_key: { foo: "bar" })
      agent = Riffer::Agent.from_h(dict, context: nil)

      expect(agent).must_be_instance_of Riffer::Agent
    end

    describe "max_steps" do
      it "decodes -1 as unlimited (nil)" do
        dict = build_agent_class.new.to_h.merge(max_steps: -1)

        expect(Riffer::Agent.from_h(dict, context: nil).config.max_steps).must_be_nil
      end

      it "also decodes a literal null as unlimited" do
        dict = build_agent_class.new.to_h.merge(max_steps: nil)

        expect(Riffer::Agent.from_h(dict, context: nil).config.max_steps).must_be_nil
      end

      it "decodes a finite integer" do
        dict = build_agent_class.new.to_h.merge(max_steps: 8)

        expect(Riffer::Agent.from_h(dict, context: nil).config.max_steps).must_equal 8
      end

      it "falls back to the default when the key is absent" do
        dict = build_agent_class.new.to_h
        dict.delete(:max_steps)

        expect(Riffer::Agent.from_h(dict, context: nil).config.max_steps).must_equal Riffer::Agent::Config::DEFAULT_MAX_STEPS
      end

      it "round-trips unlimited through nil -> -1 -> nil" do
        klass = build_agent_class { max_steps nil }

        rebuilt = Riffer::Agent.from_h(klass.new.to_h, context: nil)

        expect(rebuilt.config.max_steps).must_be_nil
      end
    end

    describe "session" do
      it "seeds a fresh session with the dict's instructions when omitted" do
        dict = build_agent_class.new.to_h
        agent = Riffer::Agent.from_h(dict, context: nil)

        expect(agent.session.messages.map(&:role)).must_equal [:system]
        expect(agent.session.messages.first.content).must_equal "You are helpful."
      end

      it "uses a provided session verbatim to seed conversation history" do
        dict = build_agent_class.new.to_h
        history = [
          Riffer::Messages::System.new("You are helpful."),
          Riffer::Messages::User.new("Hello"),
          Riffer::Messages::Assistant.new("Hi there!"),
        ]
        session = Riffer::Agent::Session.new(messages: history)

        agent = Riffer::Agent.from_h(dict, context: nil, session: session)

        expect(agent.session).must_be_same_as session
        expect(agent.session.messages.map(&:content)).must_equal ["You are helpful.", "Hello", "Hi there!"]
      end

      it "forwards the session through from_json too" do
        json = build_agent_class.new.to_json
        history = [Riffer::Messages::System.new("You are helpful."), Riffer::Messages::User.new("Resume me")]
        session = Riffer::Agent::Session.new(messages: history)

        agent = Riffer::Agent.from_json(json, context: nil, session: session)

        expect(agent.session.messages.last.content).must_equal "Resume me"
      end

      it "does not re-inject the dict's instructions into a provided session" do
        dict = build_agent_class.new.to_h
        session = Riffer::Agent::Session.new(messages: [Riffer::Messages::User.new("No system message here")])

        agent = Riffer::Agent.from_h(dict, context: nil, session: session)

        expect(agent.session.messages.map(&:role)).must_equal [:user]
      end
    end

    it "raises VersionError on an unsupported schema_version" do
      dict = build_agent_class.new.to_h.merge(schema_version: 999)

      expect { Riffer::Agent.from_h(dict, context: nil) }.must_raise Riffer::Agent::Serializer::VersionError
    end

    it "raises a Riffer::ArgumentError subclass for VersionError" do
      expect(Riffer::Agent::Serializer::VersionError.ancestors).must_include Riffer::ArgumentError
    end
  end

  describe "JSON helpers" do
    it "round-trips through to_json / from_json without manual parsing" do
      json = build_agent_class { uses_tools [SerializerWeatherTool] }.new.to_json
      agent = Riffer::Agent.from_json(json, context: nil)

      expect(json).must_be_instance_of String
      expect(agent.config.identifier).must_equal "support"
      expect(agent.tools.map(&:name)).must_equal ["serializer_weather_tool"]
    end

    it "reconstructs the model string from the resolved provider and model name" do
      klass = stub_agent("Dyn") do
        model -> { "mock/riffer-1" }
      end

      expect(klass.new.to_json).must_match(%r{"model":"mock/riffer-1"})
    end
  end

  describe "tool hydration" do
    describe "default shell resolver" do
      it "synthesizes shells that pass validate_as_tool!" do
        dict = build_agent_class { uses_tools [SerializerWeatherTool] }.new.to_h
        shell = Riffer::Agent.from_h(dict, context: nil).tools.first

        expect(shell.validate_as_tool!).must_equal true
        expect(shell.name).must_equal "serializer_weather_tool"
      end

      it "advertises the descriptor's parameters schema" do
        dict = build_agent_class { uses_tools [SerializerWeatherTool] }.new.to_h
        shell = Riffer::Agent.from_h(dict, context: nil).tools.first

        expect(shell.parameters_schema[:properties]["city"][:type]).must_equal "string"
      end

      it "raises a clear error if a shell's #call is invoked in-process" do
        dict = build_agent_class { uses_tools [SerializerWeatherTool] }.new.to_h
        shell = Riffer::Agent.from_h(dict, context: nil).tools.first

        error = expect { shell.new.call(context: nil, city: "NYC") }.must_raise Riffer::Error
        expect(error.message).must_match(/remote Riffer::Tools::Runtime/)
      end

      it "renders the strict schema the original tool renders" do
        tool = stub_tool("SearchRecords") do
          description "Search records"
          params do
            required :query, :string
            optional :limit, :integer, default: 10
          end
        end
        json = build_agent_class { uses_tools [tool] }.new.to_json
        shell = Riffer::Agent.from_json(json, context: nil).tools.first
        saved = JSON.parse(json, symbolize_names: true)[:tools].first[:parameters_schema]

        expect(shell.strict_schema?).must_equal true
        expect(shell.parameters_schema(strict: true)).must_equal tool.parameters_schema(strict: true)
        expect(shell.parameters_schema).must_equal saved
      end

      it "keeps a schema Riffer::Params can't express exactly, and is not strict" do
        schema = {
          type: "object",
          properties: { limit: { type: "integer", minimum: 1 } },
          required: [],
        }
        descriptor = { name: "search", description: "Search", parameters_schema: schema }
        dict = build_agent_class.new.to_h.merge(tools: [descriptor])
        shell = Riffer::Agent.from_h(dict, context: nil).tools.first

        expect(shell.strict_schema?).must_equal false
        expect(shell.parameters_schema(strict: true)).must_equal schema
      end

      it "keeps a schema with a boolean subschema, and is not strict" do
        schema = { type: "object", properties: { filters: true }, required: [] }
        descriptor = { name: "search", description: "Search", parameters_schema: schema }
        dict = build_agent_class.new.to_h.merge(tools: [descriptor])
        shell = Riffer::Agent.from_h(dict, context: nil).tools.first

        expect(shell.strict_schema?).must_equal false
        expect(shell.parameters_schema(strict: true)).must_equal schema
      end

      it "is not strict when the schema has no strict form" do
        schema = {
          type: "object",
          properties: { filters: { type: "object" } },
          required: ["filters"],
          additionalProperties: false,
        }
        descriptor = { name: "search", description: "Search", parameters_schema: schema }
        dict = build_agent_class.new.to_h.merge(tools: [descriptor])
        shell = Riffer::Agent.from_h(dict, context: nil).tools.first

        expect(shell.strict_schema?).must_equal false
        expect(shell.parameters_schema(strict: true)).must_equal schema
      end

      it "reaches a stable fixed point after the first rebuild" do
        dict = build_agent_class { uses_tools [SerializerWeatherTool] }.new.to_h
        once = Riffer::Agent.from_h(dict, context: nil).to_h
        twice = Riffer::Agent.from_h(once, context: nil).to_h

        expect(twice).must_equal once
      end
    end

    describe "custom resolver (registry lookup)" do
      it "rebuilds the real tool class and runs it in-process" do
        dict = build_agent_class { uses_tools [SerializerWeatherTool] }.new.to_h
        registry = { "serializer_weather_tool" => SerializerWeatherTool }
        agent = Riffer::Agent.from_h(dict, context: nil, tool_resolver: ->(d) { registry.fetch(d[:name]) })

        expect(agent.tools.first).must_equal SerializerWeatherTool
        expect(agent.tool_runtime).must_be_instance_of Riffer::Tools::Runtime::Inline
      end

      it "is byte-stable with the origin dict" do
        dict = build_agent_class { uses_tools [SerializerWeatherTool] }.new.to_h
        registry = { "serializer_weather_tool" => SerializerWeatherTool }
        rebuilt = Riffer::Agent.from_h(dict, context: nil, tool_resolver: ->(d) { registry.fetch(d[:name]) })

        expect(rebuilt.to_h).must_equal dict
      end
    end

    describe "injected provider" do
      let(:provider) { Riffer::Providers::Mock.new }

      it "leaves the provider out of the hash" do
        agent_class = build_agent_class

        expect(agent_class.new(provider: provider).to_h).must_equal agent_class.new.to_h
      end

      it "uses the provider passed to from_h" do
        agent = Riffer::Agent.from_h(build_agent_class.new.to_h, provider: provider)

        expect(agent.provider).must_be_same_as provider
      end

      it "uses the provider passed to from_json" do
        agent = Riffer::Agent.from_json(build_agent_class.new.to_json, provider: provider)

        expect(agent.provider).must_be_same_as provider
      end
    end

    describe "injected tool_runtime" do
      it "uses the injected runtime for shells" do
        runtime = Riffer::Tools::Runtime::Inline.new
        dict = build_agent_class { uses_tools [SerializerWeatherTool] }.new.to_h
        agent = Riffer::Agent.from_h(dict, context: nil, tool_runtime: runtime)

        expect(agent.tool_runtime).must_be_same_as runtime
      end
    end
  end
end
