# frozen_string_literal: true

require "test_helper"

class RunTracingBlockingInputGuardrail < Riffer::Guardrail
  def process_input(_messages, context:)
    block("Input blocked")
  end
end

class RunTracingBlockingOutputGuardrail < Riffer::Guardrail
  def process_output(_response, messages:, context:)
    block("Output blocked")
  end
end

class RunTracingPassingGuardrail < Riffer::Guardrail
end

class RunTracingTransformInputGuardrail < Riffer::Guardrail
  def process_input(messages, context:)
    transform(messages)
  end
end

class RunTracingRaisingGuardrail < Riffer::Guardrail
  def process_input(_messages, context:)
    raise "guardrail boom"
  end
end

class RunProviderMetadataProvider < Riffer::Providers::Mock
  private

  def extract_provider_metadata(_response, _params, request:)
    { "upstream" => "us-east-1" }
  end

  def execute_stream(params, yielder, request:)
    yield_provider_metadata(yielder, { "upstream" => "us-east-1", "zone" => "a" })
    super
    yield_provider_metadata(yielder, {})
    yield_provider_metadata(yielder, { "upstream" => "eu-west-1" })
  end
end

describe Riffer::Agent::Run do
  let(:agent_class) do
    stub_agent do
      identifier "test-agent"
      model "mock/riffer-1"
      instructions "You are a helpful assistant."
    end
  end

  describe ".generate" do
    it "returns a Riffer::Agent::Response" do
      agent = agent_class.new
      response = Riffer::Agent::Run.generate(agent: agent, prompt: "hi")

      expect(response).must_be_instance_of Riffer::Agent::Response
    end

    it "reports the model of the run's last assistant message" do
      agent = agent_class.new
      agent.provider.stub_response("Hi", model: "riffer-1-2026-03-17")
      response = Riffer::Agent::Run.generate(agent: agent, prompt: "hi")

      expect(response.model).must_equal "riffer-1-2026-03-17"
      expect(agent.session.messages.last.model).must_equal "riffer-1-2026-03-17"
    end

    it "reports the requested model when the provider reports none" do
      agent = agent_class.new

      expect(Riffer::Agent::Run.generate(agent: agent, prompt: "hi").model).must_equal "riffer-1"
    end

    it "raises when files: is given without a prompt" do
      agent = agent_class.new
      err = expect do
        Riffer::Agent::Run.generate(
          agent: agent,
          files: [{ url: "https://x.com/a.png", media_type: "image/png" }],
        )
      end.must_raise Riffer::ArgumentError
      expect(err.message).must_match(/files: requires a prompt/)
    end
  end

  describe ".stream" do
    it "returns an Enumerator" do
      agent = agent_class.new

      expect(Riffer::Agent::Run.stream(agent: agent, prompt: "hi")).must_be_instance_of Enumerator
    end

    it "returns the run response when the enumerator is consumed with a block" do
      agent = agent_class.new

      response = Riffer::Agent::Run.stream(agent: agent, prompt: "hi").each { |_| }

      expect(response).must_be_instance_of Riffer::Agent::Response
      expect(response.outcome.reason).must_equal :completed
      expect(response.content).must_equal agent.session.messages.last.content
    end

    it "stamps the streamed finish reason on the accumulated assistant message" do
      agent = agent_class.new
      Riffer::Agent::Run.stream(agent: agent, prompt: "hi").each { |_| }

      expect(agent.session.messages.last.finish_reason).must_equal :stop
    end

    it "stamps the streamed model on the accumulated assistant message and the response" do
      agent = agent_class.new
      agent.provider.stub_response("Hi", model: "riffer-1-2026-03-17")
      response = Riffer::Agent::Run.stream(agent: agent, prompt: "hi").each { |_| }

      expect([response.model, agent.session.messages.last.model]).must_equal ["riffer-1-2026-03-17"] * 2
    end

    it "stamps the requested model on the accumulated assistant message when the stream reports none" do
      agent = agent_class.new
      Riffer::Agent::Run.stream(agent: agent, prompt: "hi").each { |_| }

      expect(agent.session.messages.last.model).must_equal "riffer-1"
    end

    it "raises when structured_output is configured" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        structured_output do
          required :sentiment, :string
        end
      end
      agent = klass.new
      err = expect { agent.stream("hi") }.must_raise Riffer::ArgumentError
      expect(err.message).must_match(/Structured output is not supported with streaming/)
    end

    it "raises when files: is given without a prompt" do
      agent = agent_class.new
      err = expect { agent.stream(nil, files: [{ url: "https://x.com/a.png", media_type: "image/png" }]) }.must_raise Riffer::ArgumentError
      expect(err.message).must_match(/files: requires a prompt/)
    end
  end

  describe "provider metadata" do
    before { Riffer::Providers::Repository.register(:provider_metadata) { RunProviderMetadataProvider } }
    after { Riffer::Providers::Repository.unregister(:provider_metadata) }

    let(:agent_class) do
      stub_agent("Agent") do
        model "provider_metadata/riffer-1"
      end
    end

    it "keeps the provider's metadata on the assistant message from #generate" do
      agent = agent_class.new
      agent.generate("hi")

      expect(agent.session.messages.last.provider_metadata).must_equal({ "upstream" => "us-east-1" })
    end

    it "merges the streamed ProviderMetadataDone events onto the accumulated assistant message" do
      agent = agent_class.new
      agent.stream("hi").each { |_| }

      expect(agent.session.messages.last.provider_metadata).must_equal({ "upstream" => "eu-west-1", "zone" => "a" })
    end

    it "yields the ProviderMetadataDone events to the stream consumer" do
      events = agent_class.new.stream("hi").to_a

      expect(events.grep(Riffer::StreamEvents::ProviderMetadataDone).size).must_equal 2
    end

    it "leaves provider_metadata empty when the stream emits no ProviderMetadataDone" do
      agent = stub_agent("Agent") { model "mock/riffer-1" }.new
      agent.stream("hi").each { |_| }

      expect(agent.session.messages.last.provider_metadata).must_equal({})
    end
  end

  describe "#generate with structured_output" do
    it "returns Response with parsed structured_output from class-level schema" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        structured_output do
          required :sentiment, :string
          required :score, :number
        end
      end

      agent = klass.new
      provider = agent.provider
      provider.stub_response('{"sentiment":"positive","score":0.9}')

      result = agent.generate("Analyze sentiment")

      expect(result.structured_output).must_equal({ sentiment: "positive", score: 0.9 })
    end

    it "sets structured_output to nil when LLM returns invalid JSON" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        structured_output do
          required :sentiment, :string
        end
      end

      agent = klass.new
      provider = agent.provider
      provider.stub_response("This is not JSON")

      result = agent.generate("Analyze sentiment")

      expect(result.structured_output).must_be_nil
    end

    it "preserves raw content when structured_output parsing fails" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        structured_output do
          required :sentiment, :string
        end
      end

      agent = klass.new
      provider = agent.provider
      provider.stub_response("This is not JSON")

      result = agent.generate("Analyze sentiment")

      expect(result.content).must_equal "This is not JSON"
    end

    it "works with Params instance at class level" do
      params = Riffer::Params.new
      params.required(:sentiment, :string)

      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        structured_output params
      end

      agent = klass.new
      provider = agent.provider
      provider.stub_response('{"sentiment":"positive"}')

      result = agent.generate("Analyze")

      expect(result.structured_output).must_equal({ sentiment: "positive" })
    end

    it "returns nil structured_output when structured_output is not configured" do
      agent = agent_class.new
      result = agent.generate("Hello")

      expect(result.structured_output).must_be_nil
    end

    it "stores structured_output hash on the assistant message in agent.session.messages" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        structured_output do
          required :sentiment, :string
        end
      end

      agent = klass.new
      provider = agent.provider
      provider.stub_response('{"sentiment":"positive"}')

      agent.generate("Analyze sentiment")
      # TODO: Replace with rfind when minimum Ruby is 4.0+
      last_assistant = agent.session.messages.reverse.find { |m| m.is_a?(Riffer::Messages::Assistant) }

      expect(last_assistant.structured_output?).must_equal true
      expect(last_assistant.structured_output).must_equal({ sentiment: "positive" })
    end

    it "makes structured_output available via on_message callback" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        structured_output do
          required :sentiment, :string
        end
      end

      agent = klass.new
      provider = agent.provider
      provider.stub_response('{"sentiment":"positive"}')

      callback_msg = nil
      agent.session.on_message do |msg|
        callback_msg = msg if msg.is_a?(Riffer::Messages::Assistant)
      end
      agent.generate("Analyze sentiment")

      expect(callback_msg.structured_output?).must_equal true
      expect(callback_msg.structured_output).must_equal({ sentiment: "positive" })
    end
  end

  describe "#generate with the prompted structured_output strategy" do
    let(:prompted_agent_class) do
      stub_agent("Agent") do
        model "mock/riffer-1"
        instructions "You are a sentiment analyzer."
        structured_output strategy: :prompted do
          required :sentiment, :string
        end
      end
    end

    let(:schema_instructions) { prompted_agent_class.new.structured_output.prompt_instructions }

    it "does not send the native structured_output field to the provider" do
      agent = prompted_agent_class.new
      agent.provider.stub_response('{"sentiment":"positive"}')
      agent.generate("Analyze")

      expect(agent.provider.calls.last.key?(:structured_output)).must_equal false
    end

    it "appends the schema to the user message and leaves the system instructions alone" do
      agent = prompted_agent_class.new
      agent.provider.stub_response('{"sentiment":"positive"}')
      agent.generate("Analyze")

      expect(agent.provider.calls.last[:messages].map { |m| m.slice(:role, :content) }).must_equal [
        { role: :system, content: "You are a sentiment analyzer." },
        { role: :user, content: "Analyze\n\n#{schema_instructions}" },
      ]
    end

    it "sends the schema on every step of a tool loop" do
      tc = stub_tool("PromptedLookupTool") do
        description "Test tool"
        def call(context:)
          text("done")
        end
      end
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [tc]
        structured_output(strategy: :prompted) { required :sentiment, :string }
      end
      agent = klass.new
      agent.provider.stub_response("", tool_calls: [{ name: "prompted_lookup_tool", arguments: "{}" }])
      agent.provider.stub_response('{"sentiment":"positive"}')
      agent.generate("Analyze")

      schema_counts = agent.provider.calls.map do |call|
        call[:messages].count { |m| m[:content]&.end_with?(agent.structured_output.prompt_instructions) }
      end

      expect(schema_counts).must_equal [1, 1]
    end

    it "keeps the schema out of the session history" do
      agent = prompted_agent_class.new
      agent.provider.stub_response('{"sentiment":"positive"}')
      result = agent.generate("Analyze")

      expect(result.messages.none? { |m| m.content.include?(schema_instructions) }).must_equal true
      expect(agent.session.messages.take(2).map(&:content)).must_equal ["You are a sentiment analyzer.", "Analyze"]
    end

    it "returns the validated object with the JSON text as content" do
      agent = prompted_agent_class.new
      agent.provider.stub_response("```json\n{\"sentiment\":\"positive\"}\n```")
      result = agent.generate("Analyze")

      expect([result.outcome.reason, result.structured_output]).must_equal [:completed, { sentiment: "positive" }]
      expect(result.content).must_equal '{"sentiment":"positive"}'
      expect(agent.session.messages.last.structured_output).must_equal({ sentiment: "positive" })
    end

    it "is :invalid_structured_output when the reply fails validation" do
      agent = prompted_agent_class.new
      agent.provider.stub_response('{"mood":"positive"}')
      result = agent.generate("Analyze")

      expect(result.structured_output).must_be_nil
      expect(result.outcome.reason).must_equal :invalid_structured_output
      expect(result.outcome.detail).must_include "sentiment is required"
    end

    it "is :invalid_structured_output when the reply has no JSON" do
      agent = prompted_agent_class.new
      agent.provider.stub_response("I think it is positive.")
      result = agent.generate("Analyze")

      expect(result.outcome.reason).must_equal :invalid_structured_output
      expect(agent.session.messages.last.structured_output?).must_equal false
    end
  end

  describe "#generate outcome" do
    let(:schema_agent_class) do
      stub_agent("Agent") do
        model "mock/riffer-1"
        structured_output do
          required :a, :integer
        end
      end
    end

    it "is :completed with nil detail when the run finishes normally" do
      result = agent_class.generate("Hello")

      expect([result.outcome.reason, result.outcome.detail]).must_equal [:completed, nil]
    end

    it "is :completed with structured_output populated when the schema validates" do
      agent = schema_agent_class.new
      agent.provider.stub_response('{"a": 1}')
      result = agent.generate("Go")

      expect([result.outcome.reason, result.outcome.detail]).must_equal [:completed, nil]
      expect(result.structured_output).must_equal({ a: 1 })
    end

    it "is :completed when the structured output is wrapped in a code fence" do
      agent = schema_agent_class.new
      agent.provider.stub_response("```json\n{\"a\": 1}\n```")
      result = agent.generate("Go")

      expect([result.outcome.reason, result.outcome.detail]).must_equal [:completed, nil]
      expect(result.structured_output).must_equal({ a: 1 })
      expect(agent.session.messages.last.structured_output).must_equal({ a: 1 })
    end

    it "returns the JSON without its code fence as content and keeps the raw reply in the session" do
      agent = schema_agent_class.new
      agent.provider.stub_response("```json\n{\"a\": 1}\n```")
      result = agent.generate("Go")

      expect(result.content).must_equal '{"a": 1}'
      expect(agent.session.messages.last.content).must_equal "```json\n{\"a\": 1}\n```"
    end

    it "keeps the raw reply as content when a recovered object fails the schema" do
      agent = schema_agent_class.new
      agent.provider.stub_response('Here you go: {"b": 1}')
      result = agent.generate("Go")

      expect(result.content).must_equal 'Here you go: {"b": 1}'
    end

    it "is :invalid_structured_output with the validation error when a required key is missing" do
      agent = schema_agent_class.new
      agent.provider.stub_response('{"b": 1}')
      result = agent.generate("Go")

      expect(result.structured_output).must_be_nil
      expect(result.outcome.reason).must_equal :invalid_structured_output
      expect(result.outcome.detail).must_include "a is required"
    end

    it "is :invalid_structured_output with the parse error when the content is not JSON" do
      agent = schema_agent_class.new
      agent.provider.stub_response("not json")
      result = agent.generate("Go")

      expect(result.structured_output).must_be_nil
      expect(result.outcome.reason).must_equal :invalid_structured_output
      expect(result.outcome.detail).must_match(/\AJSON parse error/)
    end

    it "is :guardrail_blocked with the tripwire reason" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
      end
      klass.guardrail(:before, with: RunTracingBlockingInputGuardrail)
      result = klass.generate("Hello")

      expect([result.outcome.reason, result.outcome.detail]).must_equal [:guardrail_blocked, "Input blocked"]
    end

    it "is :interrupted with the interrupt reason" do
      agent = agent_class.new
      agent.session.on_message { |_msg| agent.interrupt!("needs approval") }
      result = agent.generate("Hello")

      expect([result.outcome.reason, result.outcome.detail]).must_equal [:interrupted, "needs approval"]
    end

    it "is :interrupted with nil detail when no reason is given" do
      agent = agent_class.new
      agent.session.on_message { |_msg| agent.interrupt! }
      result = agent.generate("Hello")

      expect([result.outcome.reason, result.outcome.detail]).must_equal [:interrupted, nil]
    end

    it "reports the provider finish reason ahead of a structured output failure" do
      agent = schema_agent_class.new
      agent.provider.stub_response('{"b": 1}', finish_reason: :length)
      result = agent.generate("Go")

      expect(result.structured_output).must_be_nil
      expect([result.outcome.reason, result.outcome.detail]).must_equal [:length, nil]
    end

    it "reports the interrupt ahead of the provider finish reason" do
      agent = agent_class.new
      agent.provider.stub_response("Truncated", finish_reason: :length)
      agent.session.on_message { |_msg| agent.interrupt!("stop") }
      result = agent.generate("Hello")

      expect([result.outcome.reason, result.outcome.detail]).must_equal [:interrupted, "stop"]
    end
  end

  describe "#stream with structured_output" do
    it "raises ArgumentError when class-level structured_output is configured" do
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        structured_output do
          required :sentiment, :string
        end
      end

      agent = klass.new
      error = expect { agent.stream("Hello") }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/Structured output is not supported with streaming/)
    end

    it "works normally without structured_output" do
      agent = agent_class.new
      result = agent.stream("Hello")

      expect(result).must_be_instance_of Enumerator
    end
  end

  describe "#generate with guardrails" do
    let(:transform_guardrail_class) do
      Class.new(Riffer::Guardrail) do
        def process_input(messages, context:)
          transform(
            messages.map do |m|
              case m
              when Riffer::Messages::User
                Riffer::Messages::User.new("[INPUT] #{m.content}")
              else
                m
              end
            end,
          )
        end

        def process_output(response, messages:, context:)
          transform(Riffer::Messages::Assistant.new("[OUTPUT] #{response.content}"))
        end
      end
    end

    let(:block_input_guardrail_class) do
      Class.new(Riffer::Guardrail) do
        def process_input(_messages, context:)
          block("Input blocked", metadata: { reason: "test" })
        end
      end
    end

    let(:block_output_guardrail_class) do
      Class.new(Riffer::Guardrail) do
        def process_output(_response, messages:, context:)
          block("Output blocked", metadata: { reason: "test" })
        end
      end
    end

    it "returns Response object" do
      result = agent_class.generate("Hello")

      expect(result).must_be_instance_of Riffer::Agent::Response
    end

    it "response is not blocked without guardrails" do
      result = agent_class.generate("Hello")

      expect(result.outcome.reason).must_equal :completed
    end

    it "response content is accessible" do
      result = agent_class.generate("Hello")

      expect(result.content).wont_be_empty
    end

    describe "with before guardrail that blocks" do
      let(:agent_with_blocking_input) do
        gr = block_input_guardrail_class
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
        end
        klass.guardrail(:before, with: gr)
        klass
      end

      it "returns blocked response" do
        result = agent_with_blocking_input.generate("Hello")

        expect(result.outcome.reason).must_equal :guardrail_blocked
      end

      it "has tripwire with reason" do
        result = agent_with_blocking_input.generate("Hello")

        expect(result.tripwire.reason).must_equal "Input blocked"
      end

      it "has tripwire with phase" do
        result = agent_with_blocking_input.generate("Hello")

        expect(result.tripwire.phase).must_equal :before
      end

      it "has tripwire with guardrail" do
        result = agent_with_blocking_input.generate("Hello")

        expect(result.tripwire.guardrail).must_equal block_input_guardrail_class
      end

      it "has tripwire with metadata" do
        result = agent_with_blocking_input.generate("Hello")

        expect(result.tripwire.metadata).must_equal({ reason: "test" })
      end

      it "has empty content" do
        result = agent_with_blocking_input.generate("Hello")

        expect(result.content).must_equal ""
      end
    end

    describe "with after guardrail that blocks" do
      let(:agent_with_blocking_output) do
        gr = block_output_guardrail_class
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
        end
        klass.guardrail(:after, with: gr)
        klass
      end

      it "returns blocked response" do
        result = agent_with_blocking_output.generate("Hello")

        expect(result.outcome.reason).must_equal :guardrail_blocked
      end

      it "has tripwire with after phase" do
        result = agent_with_blocking_output.generate("Hello")

        expect(result.tripwire.phase).must_equal :after
      end

      it "has tripwire with reason" do
        result = agent_with_blocking_output.generate("Hello")

        expect(result.tripwire.reason).must_equal "Output blocked"
      end
    end

    describe "with transform guardrails" do
      let(:agent_with_transform) do
        gr = transform_guardrail_class
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
        end
        klass.guardrail(:around, with: gr)
        klass
      end

      it "transforms input messages" do
        agent = agent_with_transform.new
        agent.generate("Hello")
        user_message = agent.session.messages.find { |m| m.is_a?(Riffer::Messages::User) }

        expect(user_message.content).must_equal "[INPUT] Hello"
      end

      it "transforms output response" do
        result = agent_with_transform.generate("Hello")

        expect(result.content).must_match(/\[OUTPUT\]/)
      end

      it "returns unblocked response" do
        result = agent_with_transform.generate("Hello")

        expect(result.outcome.reason).must_equal :completed
      end

      it "response is modified" do
        result = agent_with_transform.generate("Hello")

        expect(result.modified?).must_equal true
      end

      it "response has modifications with correct guardrail" do
        result = agent_with_transform.generate("Hello")
        guardrails = result.modifications.map(&:guardrail)

        expect(guardrails).must_include transform_guardrail_class
      end

      it "after phase modifications have remapped message indices" do
        result = agent_with_transform.generate("Hello")
        after_mods = result.modifications.select { |m| m.phase == :after }

        expect(after_mods).wont_be_empty
        after_mods.each { |m| expect(m.message_indices.first).must_be :>, 0 }
      end
    end

    describe "without guardrails" do
      it "response modifications is empty" do
        result = agent_class.generate("Hello")

        expect(result.modifications).must_be_empty
      end

      it "response is not modified" do
        result = agent_class.generate("Hello")

        expect(result.modified?).must_equal false
      end
    end
  end

  describe "#stream with guardrails" do
    let(:block_input_guardrail_class) do
      Class.new(Riffer::Guardrail) do
        def process_input(_messages, context:)
          block("Input blocked")
        end
      end
    end

    let(:block_output_guardrail_class) do
      Class.new(Riffer::Guardrail) do
        def process_output(_response, messages:, context:)
          block("Output blocked")
        end
      end
    end

    describe "with before guardrail that blocks" do
      let(:agent_with_blocking_input) do
        gr = block_input_guardrail_class
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
        end
        klass.guardrail(:before, with: gr)
        klass
      end

      it "yields tripwire event" do
        events = agent_with_blocking_input.stream("Hello").to_a
        tripwire_event = events.find { |e| e.is_a?(Riffer::StreamEvents::GuardrailTripwire) }

        expect(tripwire_event).wont_be_nil
      end

      it "tripwire event has reason" do
        events = agent_with_blocking_input.stream("Hello").to_a
        tripwire_event = events.find { |e| e.is_a?(Riffer::StreamEvents::GuardrailTripwire) }

        expect(tripwire_event.reason).must_equal "Input blocked"
      end

      it "tripwire event has before phase" do
        events = agent_with_blocking_input.stream("Hello").to_a
        tripwire_event = events.find { |e| e.is_a?(Riffer::StreamEvents::GuardrailTripwire) }

        expect(tripwire_event.phase).must_equal :before
      end
    end

    describe "with after guardrail that blocks" do
      let(:agent_with_blocking_output) do
        gr = block_output_guardrail_class
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
        end
        klass.guardrail(:after, with: gr)
        klass
      end

      it "yields tripwire event" do
        events = agent_with_blocking_output.stream("Hello").to_a
        tripwire_event = events.find { |e| e.is_a?(Riffer::StreamEvents::GuardrailTripwire) }

        expect(tripwire_event).wont_be_nil
      end

      it "tripwire event has after phase" do
        events = agent_with_blocking_output.stream("Hello").to_a
        tripwire_event = events.find { |e| e.is_a?(Riffer::StreamEvents::GuardrailTripwire) }

        expect(tripwire_event.phase).must_equal :after
      end

      it "still yields text events before blocking" do
        events = agent_with_blocking_output.stream("Hello").to_a
        text_events = events.grep(Riffer::StreamEvents::TextDelta)

        expect(text_events).wont_be_empty
      end
    end

    describe "with transform guardrails" do
      let(:transform_guardrail_class) do
        Class.new(Riffer::Guardrail) do
          def process_input(messages, context:)
            transform(
              messages.map do |m|
                case m
                when Riffer::Messages::User
                  Riffer::Messages::User.new("[INPUT] #{m.content}")
                else
                  m
                end
              end,
            )
          end
        end
      end

      let(:agent_with_stream_transform) do
        gr = transform_guardrail_class
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
        end
        klass.guardrail(:before, with: gr)
        klass
      end

      it "emits GuardrailModification events on transforms" do
        events = agent_with_stream_transform.stream("Hello").to_a
        mod_events = events.grep(Riffer::StreamEvents::GuardrailModification)

        expect(mod_events).wont_be_empty
      end

      it "GuardrailModification event has correct guardrail" do
        events = agent_with_stream_transform.stream("Hello").to_a
        mod_event = events.find { |e| e.is_a?(Riffer::StreamEvents::GuardrailModification) }

        expect(mod_event.guardrail).must_equal transform_guardrail_class
      end
    end
  end

  describe "token usage tracking with #generate" do
    let(:token_usage) { Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50) }

    it "tracks token usage from response" do
      agent = agent_class.new
      provider = agent.provider
      provider.stub_response("Hello!", token_usage: token_usage)
      agent.generate("Hi")

      expect(agent.context.token_usage).wont_be_nil
      expect(agent.context.token_usage.input_tokens).must_equal 100
      expect(agent.context.token_usage.output_tokens).must_equal 50
    end

    it "accumulates token usage across tool loops" do
      tool_class = stub_tool("TokenUsageTestTool") do
        description "Test tool"
        def call(context:)
          text("done")
        end
      end

      tc = tool_class
      agent_with_tools = stub_agent("AgentWithTools") do
        model "mock/riffer-1"
        uses_tools [tc]
      end

      agent = agent_with_tools.new
      provider = agent.provider
      token_usage1 = Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50)
      token_usage2 = Riffer::Providers::TokenUsage.new(input_tokens: 150, output_tokens: 75)
      provider.stub_response(
        "",
        tool_calls: [{ name: "token_usage_test_tool", arguments: "{}" }],
        token_usage: token_usage1,
      )
      provider.stub_response("Done!", token_usage: token_usage2)

      agent.generate("Call tool")

      expect(agent.context.token_usage.input_tokens).must_equal 250
      expect(agent.context.token_usage.output_tokens).must_equal 125
    end

    it "does not track nil token usage" do
      agent = agent_class.new
      provider = agent.provider
      provider.stub_response("Hello!")
      agent.generate("Hi")

      expect(agent.context.token_usage).must_be_nil
    end

    it "attaches token usage to assistant messages" do
      agent = agent_class.new
      provider = agent.provider
      provider.stub_response("Hello!", token_usage: token_usage)
      agent.generate("Hi")
      assistant = agent.session.messages.find { |m| m.is_a?(Riffer::Messages::Assistant) }

      expect(assistant.token_usage).must_equal token_usage
    end

    it "exposes per-run usage on the response" do
      agent = agent_class.new
      agent.provider.stub_response("Hello!", token_usage: token_usage)
      response = agent.generate("Hi")

      expect(response.token_usage.to_h).must_equal({ input_tokens: 100, output_tokens: 50 })
    end

    it "returns nil response usage when the provider reports none" do
      agent = agent_class.new
      agent.provider.stub_response("Hello!")
      response = agent.generate("Hi")

      expect(response.token_usage).must_be_nil
    end

    it "scopes response usage to the run while context usage accumulates" do
      agent = agent_class.new
      agent.provider.stub_response(
        "First",
        token_usage: Riffer::Providers::TokenUsage.new(
          input_tokens: 100,
          output_tokens: 50,
        ),
      )
      agent.provider.stub_response(
        "Second",
        token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 10, output_tokens: 5),
      )
      agent.generate("Hi")
      response = agent.generate("Again")

      expect([response.token_usage.to_h, agent.context.token_usage.to_h]).must_equal [
        { input_tokens: 10, output_tokens: 5 },
        { input_tokens: 110, output_tokens: 55 },
      ]
    end

    it "carries usage on a response blocked by an after guardrail" do
      gr = Class.new(Riffer::Guardrail) do
        def process_output(_response, messages:, context:)
          block("Output blocked")
        end
      end
      klass = stub_agent("Agent") { model "mock/riffer-1" }
      klass.guardrail(:after, with: gr)

      agent = klass.new
      agent.provider.stub_response("Hello!", token_usage: token_usage)
      response = agent.generate("Hi")

      expect(response.token_usage.to_h).must_equal({ input_tokens: 100, output_tokens: 50 })
    end

    it "returns nil response usage when a before guardrail blocks" do
      gr = Class.new(Riffer::Guardrail) do
        def process_input(_messages, context:)
          block("Input blocked")
        end
      end
      klass = stub_agent("Agent") { model "mock/riffer-1" }
      klass.guardrail(:before, with: gr)

      response = klass.new.generate("Hi")

      expect(response.token_usage).must_be_nil
    end
  end

  describe "token usage reported by tools" do
    let(:tool_class) do
      stub_tool("SummariseTool") do
        description "Test tool"
        params { required :tokens, :integer }

        def call(context:, tokens:)
          text("summary", token_usage: Riffer::Providers::TokenUsage.new(input_tokens: tokens, output_tokens: 1))
        end
      end
    end
    let(:silent_tool_class) do
      stub_tool("SilentTool") do
        description "Test tool"

        def call(context:)
          text("nothing spent")
        end
      end
    end
    let(:agent) do
      tools = [tool_class, silent_tool_class]
      stub_agent("SummarisingAgent") do
        model "mock/riffer-1"
        uses_tools tools
      end.new
    end
    let(:tool_calls) do
      [
        { name: "summarise_tool", arguments: '{"tokens":10}' },
        { name: "silent_tool", arguments: "{}" },
        { name: "summarise_tool", arguments: '{"tokens":20}' },
      ]
    end

    def stub_run(agent, tool_calls)
      agent.provider.stub_response(
        "",
        tool_calls: tool_calls,
        token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50),
      )
      agent.provider.stub_response(
        "Done!",
        token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 200, output_tokens: 60),
      )
    end

    it "adds it to the response's and the context's usage" do
      stub_run(agent, tool_calls)
      response = agent.generate("Summarise")

      expect([response.token_usage.to_h, agent.context.token_usage.to_h]).
        must_equal [{ input_tokens: 330, output_tokens: 112 }] * 2
    end

    it "adds it when the provider reports none" do
      agent.provider.stub_response("", tool_calls: tool_calls)
      agent.provider.stub_response("Done!")

      expect(agent.generate("Summarise").token_usage.to_h).must_equal({ input_tokens: 30, output_tokens: 2 })
    end

    it "records it on each tool message" do
      stub_run(agent, tool_calls)
      agent.generate("Summarise")
      usages = agent.session.messages.grep(Riffer::Messages::Tool).map { |message| message.token_usage&.input_tokens }

      expect(usages).must_equal [10, nil, 20]
    end

    it "carries it on the done events and adds it to the context when streaming" do
      stub_run(agent, tool_calls)
      done = agent.stream("Summarise").grep(Riffer::StreamEvents::ToolExecutionDone)

      expect(done.map { |event| event.token_usage&.input_tokens }).must_equal [10, nil, 20]
      expect(agent.context.token_usage.input_tokens).must_equal 330
    end

    it "counts it once across an interrupt on a tool message and a resume" do
      agent.session.on_message { |msg| agent.interrupt!("review") if msg.is_a?(Riffer::Messages::Tool) }
      stub_run(agent, tool_calls)
      interrupted = agent.generate("Summarise")
      resumed = agent.generate

      expect([interrupted, resumed].map { |response| response.token_usage.input_tokens }).must_equal [130, 200]
      expect(agent.context.token_usage.input_tokens).must_equal 330
    end

    it "adds it to the run that executes a pending call" do
      agent.session.on_message { |msg| agent.interrupt! if msg.is_a?(Riffer::Messages::Assistant) }
      stub_run(agent, tool_calls)
      interrupted = agent.generate("Summarise")
      resumed = agent.generate

      expect([interrupted, resumed].map { |response| response.token_usage.input_tokens }).must_equal [100, 230]
    end

    it "turns a value that isn't a TokenUsage into a tool error instead of failing the run" do
      careless_tool = stub_tool("CarelessTool") do
        description "Test tool"

        def call(context:)
          text("summary", token_usage: { input_tokens: 10, output_tokens: 1 })
        end
      end
      careless_agent = stub_agent("CarelessAgent") do
        model "mock/riffer-1"
        uses_tools [careless_tool]
      end.new
      stub_run(careless_agent, [{ name: "careless_tool", arguments: "{}" }])
      response = careless_agent.generate("Summarise")
      result = careless_agent.session.messages.grep(Riffer::Messages::Tool).first

      expect([result.error_type, response.token_usage.input_tokens]).must_equal [:unhandled_error, 300]
    end

    it "keeps it when a load is rejected" do
      loader = stub_tool("LoaderTool") do
        description "Test tool"

        def call(context:)
          usage = Riffer::Providers::TokenUsage.new(input_tokens: 10, output_tokens: 1)
          load_tools([self.class], token_usage: usage)
        end
      end
      loading_agent = stub_agent("LoadingAgent") do
        model "mock/riffer-1"
        uses_tools [loader]
      end.new
      stub_run(loading_agent, [{ name: "loader_tool", arguments: "{}" }])
      response = loading_agent.generate("Load")
      result = loading_agent.session.messages.grep(Riffer::Messages::Tool).first

      expect([result.error_type, result.token_usage.input_tokens]).must_equal [:invalid_tool_load, 10]
      expect(response.token_usage.input_tokens).must_equal 310
    end
  end

  describe "step count on the response" do
    it "reports one step for a single-call run" do
      agent = agent_class.new
      agent.provider.stub_response("Hello!")
      response = agent.generate("Hi")

      expect(response.steps).must_equal 1
    end

    it "accumulates steps across a tool loop" do
      tool_class = stub_tool("ResponseStepsTool") do
        description "Test tool"
        def call(context:)
          text("done")
        end
      end

      tc = tool_class
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [tc]
      end

      agent = klass.new
      agent.provider.stub_response("", tool_calls: [{ name: "response_steps_tool", arguments: "{}" }])
      agent.provider.stub_response("Done!")
      response = agent.generate("Call the tool")

      expect(response.steps).must_equal 2
    end

    it "reports zero steps when a before guardrail blocks" do
      gr = Class.new(Riffer::Guardrail) do
        def process_input(_messages, context:)
          block("Input blocked")
        end
      end
      klass = stub_agent("Agent") { model "mock/riffer-1" }
      klass.guardrail(:before, with: gr)

      response = klass.new.generate("Hi")

      expect(response.steps).must_equal 0
    end
  end

  describe "token usage tracking with #stream" do
    let(:token_usage) { Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50) }

    it "tracks token usage from TokenUsageDone event" do
      agent = agent_class.new
      provider = agent.provider
      provider.stub_response("Hello!", token_usage: token_usage)
      agent.stream("Hi").each { |_| }

      expect(agent.context.token_usage).wont_be_nil
      expect(agent.context.token_usage.input_tokens).must_equal 100
      expect(agent.context.token_usage.output_tokens).must_equal 50
    end

    it "yields TokenUsageDone event" do
      agent = agent_class.new
      provider = agent.provider
      provider.stub_response("Hello!", token_usage: token_usage)
      events = agent.stream("Hi").to_a
      token_usage_done = events.find { |e| e.is_a?(Riffer::StreamEvents::TokenUsageDone) }

      expect(token_usage_done).wont_be_nil
    end

    it "attaches token usage to assistant messages" do
      agent = agent_class.new
      provider = agent.provider
      provider.stub_response("Hello!", token_usage: token_usage)
      agent.stream("Hi").each { |_| }
      assistant = agent.session.messages.find { |m| m.is_a?(Riffer::Messages::Assistant) }

      expect(assistant.token_usage).must_equal token_usage
    end

    it "accumulates token usage across tool loops" do
      tool_class = stub_tool("StreamTokenUsageTestTool") do
        description "Test tool"
        def call(context:)
          text("done")
        end
      end

      tc = tool_class
      agent_with_tools = stub_agent("AgentWithTools") do
        model "mock/riffer-1"
        uses_tools [tc]
      end

      agent = agent_with_tools.new
      provider = agent.provider
      token_usage1 = Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50)
      token_usage2 = Riffer::Providers::TokenUsage.new(input_tokens: 150, output_tokens: 75)
      provider.stub_response(
        "",
        tool_calls: [{ name: "stream_token_usage_test_tool", arguments: "{}" }],
        token_usage: token_usage1,
      )
      provider.stub_response("Done!", token_usage: token_usage2)

      agent.stream("Call tool").each { |_| }

      expect(agent.context.token_usage.input_tokens).must_equal 250
      expect(agent.context.token_usage.output_tokens).must_equal 125
    end
  end

  describe "pending tool calls on fresh generate" do
    it "does not execute pending tool calls" do
      tool_class = stub_tool("FreshGenerateTool") do
        description "Simple tool"
        def call(context:)
          text("done")
        end
      end

      tc = tool_class
      custom_agent_class = stub_agent("CustomAgent") do
        model "mock/riffer-1"
        uses_tools [tc]
      end

      agent = custom_agent_class.new
      provider = agent.provider
      provider.stub_response(
        "",
        tool_calls: [
          { name: "fresh_generate_tool", arguments: "{}" },
        ],
      )
      provider.stub_response("Done!")

      result = agent.generate("Call tool")

      expect(result.outcome.reason).must_equal :completed
      tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

      expect(tool_messages.length).must_equal 1
    end
  end

  describe "pending tool call resume with #stream" do
    it "resumes pending tools in streaming mode" do
      tool_class = stub_tool("StreamPendingTool") do
        description "Simple tool"
        def call(context:)
          text("done")
        end
      end

      tc = tool_class
      custom_agent_class = stub_agent("CustomAgent") do
        model "mock/riffer-1"
        uses_tools [tc]
      end

      agent = custom_agent_class.new
      provider = agent.provider
      provider.stub_response(
        "",
        tool_calls: [
          { name: "stream_pending_tool", arguments: "{}" },
          { name: "stream_pending_tool", arguments: "{}" },
        ],
      )
      provider.stub_response("Done!")

      interrupted_once = false
      agent.session.on_message do |msg|
        if msg.is_a?(Riffer::Messages::Assistant) && !interrupted_once
          interrupted_once = true
          throw :riffer_interrupt
        end
      end

      events = agent.stream("Call tools").to_a
      interrupt_event = events.find { |e| e.is_a?(Riffer::StreamEvents::Interrupt) }

      expect(interrupt_event).wont_be_nil
      tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

      expect(tool_messages.length).must_equal 0

      events = agent.stream("Continue").to_a
      interrupt_event = events.find { |e| e.is_a?(Riffer::StreamEvents::Interrupt) }

      expect(interrupt_event).must_be_nil
      tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

      expect(tool_messages.length).must_equal 2
    end
  end

  describe "interrupt! with pending tool calls" do
    let(:tool_class) do
      stub_tool("InterruptPendingTool") do
        description "Slow tool"
        def call(context:)
          text("done")
        end
      end
    end

    let(:agent) do
      tc = tool_class
      stub_agent("CustomAgent") do
        model "mock/riffer-1"
        uses_tools [tc]
      end.new
    end

    before do
      agent.provider.stub_response(
        "",
        tool_calls: [
          { name: "interrupt_pending_tool", arguments: "{}" },
          { name: "interrupt_pending_tool", arguments: "{}" },
        ],
      )
      agent.session.on_message do |msg|
        agent.interrupt!(:user_interrupt) if msg.is_a?(Riffer::Messages::Assistant) && !msg.tool_calls.empty?
      end
    end

    it "leaves pending tool calls in history without placeholders" do
      result = agent.generate("Call tools")

      expect(result.outcome.reason).must_equal :interrupted
      expect(agent.session.orphaned_tool_call_ids.length).must_equal 2
      expect(agent.session.messages.grep(Riffer::Messages::Tool)).must_equal []
    end

    it "lets the caller discard the pending calls after the interrupt" do
      agent.generate("Call tools")
      _, pending = agent.session.pending_tool_calls

      filled = agent.session.discard_pending_tool_calls

      expect(filled).must_equal pending.map(&:call_id)
      expect(agent.session.orphaned_tool_call_ids).must_equal []
      error_types = agent.session.messages.grep(Riffer::Messages::Tool).map(&:error_type)

      expect(error_types).must_equal %i[interrupted interrupted]
    end
  end

  describe "max_steps interrupt with pending tool calls" do
    it "leaves the pending tool call in history without a placeholder" do
      tc = stub_tool("MaxStepsPendingTool") do
        description "Loop tool"
        def call(context:)
          text("ok")
        end
      end
      custom_class = stub_agent("CustomAgent") do
        model "mock/riffer-1"
        uses_tools [tc]
        max_steps 1
      end

      agent = custom_class.new
      agent.provider.stub_response("", tool_calls: [{ name: "max_steps_pending_tool", arguments: "{}" }])

      result = agent.generate("Loop forever")

      expect(result.outcome.reason).must_equal :max_steps
      expect(agent.session.orphaned_tool_call_ids.length).must_equal 1
      expect(agent.session.messages.last).must_be_kind_of Riffer::Messages::Assistant
    end
  end

  describe "tool calling" do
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

    let(:context_tool_class) do
      stub_tool("ContextTool") do
        description "Gets user info"

        params do
          required :field, :string
        end

        def call(context:, field:)
          text(context[field.to_sym] || "unknown")
        end
      end
    end

    describe "#generate with tools" do
      it "adds tool message after executing tool call" do
        tool_class = weather_tool_class
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "weather_tool", arguments: '{"city":"Toronto"}' },
          ],
        )
        provider.stub_response("The weather in Toronto is nice!")

        agent.generate("What's the weather in Toronto?")

        tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

        expect(tool_messages.length).must_equal 1
      end

      it "includes tool result in tool message content" do
        tool_class = weather_tool_class
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "weather_tool", arguments: '{"city":"Toronto"}' },
          ],
        )
        provider.stub_response("The weather in Toronto is nice!")

        agent.generate("What's the weather in Toronto?")

        tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

        expect(tool_messages.first.content).must_equal "Weather in Toronto: 20 degrees"
      end

      it "returns final response after tool execution" do
        tool_class = weather_tool_class
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "weather_tool", arguments: '{"city":"Toronto"}' },
          ],
        )
        provider.stub_response("The weather in Toronto is nice!")

        result = agent.generate("What's the weather in Toronto?")

        expect(result.content).must_equal "The weather in Toronto is nice!"
      end

      it "passes context to tools" do
        tool_class = context_tool_class
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new(context: { user_name: "Alice" })
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "context_tool", arguments: '{"field":"user_name"}' },
          ],
        )
        provider.stub_response("Your name is Alice!")

        agent.generate("Get my name")

        tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

        expect(tool_messages.first.content).must_equal "Alice"
      end

      it "returns error message for unknown tool" do
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools []
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "nonexistent_tool", arguments: "{}" },
          ],
        )
        provider.stub_response("I couldn't find that tool.")

        agent.generate("Call nonexistent tool")

        tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

        expect(tool_messages.first.content).must_match(/Unknown tool/)
      end

      it "sets error attributes for unknown tool" do
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools []
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "nonexistent_tool", arguments: "{}" },
          ],
        )
        provider.stub_response("I couldn't find that tool.")

        agent.generate("Call nonexistent tool")

        tool_message = agent.session.messages.find { |m| m.is_a?(Riffer::Messages::Tool) }

        expect(tool_message.error?).must_equal true
        expect(tool_message.error).must_equal "Unknown tool 'nonexistent_tool'"
        expect(tool_message.error_type).must_equal :unknown_tool
      end

      it "handles validation errors gracefully" do
        tool_class = weather_tool_class
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "weather_tool", arguments: "{}" },
          ],
        )
        provider.stub_response("Sorry, I need a city.")

        agent.generate("What's the weather?")

        tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

        expect(tool_messages.first.content).must_match(/city is required/)
      end

      it "sets error attributes for validation errors" do
        tool_class = weather_tool_class
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "weather_tool", arguments: "{}" },
          ],
        )
        provider.stub_response("Sorry, I need a city.")

        agent.generate("What's the weather?")

        tool_message = agent.session.messages.find { |m| m.is_a?(Riffer::Messages::Tool) }

        expect(tool_message.error?).must_equal true
        expect(tool_message.error_type).must_equal :validation_error
      end

      it "does not set error attributes for successful tool calls" do
        tool_class = weather_tool_class
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "weather_tool", arguments: '{"city":"Toronto"}' },
          ],
        )
        provider.stub_response("The weather in Toronto is nice!")

        agent.generate("What's the weather in Toronto?")

        tool_message = agent.session.messages.find { |m| m.is_a?(Riffer::Messages::Tool) }

        expect(tool_message.error?).must_equal false
        expect(tool_message.error).must_be_nil
        expect(tool_message.error_type).must_be_nil
      end

      it "passes tools to provider" do
        tool_class = weather_tool_class
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        agent.generate("Hello")

        expect(provider.calls.last[:tools]).wont_be_nil
      end

      it "passes correct number of tools to provider" do
        tool_class = weather_tool_class
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        agent.generate("Hello")

        expect(provider.calls.last[:tools].length).must_equal 1
      end
    end

    describe "#stream with tools" do
      it "yields tool call events" do
        tool_class = weather_tool_class
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "weather_tool", arguments: '{"city":"Toronto"}' },
          ],
        )
        provider.stub_response("The weather is nice!")

        events = agent.stream("What's the weather?").to_a

        tool_call_done_events = events.grep(Riffer::StreamEvents::ToolCallDone)

        expect(tool_call_done_events).wont_be_empty
      end

      it "adds tool messages during streaming" do
        tool_class = weather_tool_class
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "weather_tool", arguments: '{"city":"Toronto"}' },
          ],
        )
        provider.stub_response("The weather is nice!")

        agent.stream("What's the weather?").each { |_| }

        tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

        expect(tool_messages.length).must_equal 1
      end

      it "passes context in streaming mode" do
        tool_class = context_tool_class
        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new(context: { user_id: "12345" })
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "context_tool", arguments: '{"field":"user_id"}' },
          ],
        )
        provider.stub_response("Your ID is 12345!")

        agent.stream("Get my id").each { |_| }

        tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

        expect(tool_messages.first.content).must_equal "12345"
      end

      describe "tool execution events" do
        let(:paced_tool_class) do
          stub_tool("PacedTool") do
            description "Sleeps for the given seconds"

            params do
              required :seconds, :number
            end

            def call(context:, seconds:)
              sleep seconds
              text("slept #{seconds}")
            end
          end
        end

        def paced_agent(runtime)
          tool_class = paced_tool_class
          agent = stub_agent("Agent") do
            model "mock/riffer-1"
            uses_tools [tool_class]
            tool_runtime runtime
          end.new
          agent.provider.stub_response(
            "",
            tool_calls: [
              { call_id: "slow", name: "paced_tool", arguments: '{"seconds":0.1}' },
              { call_id: "fast", name: "paced_tool", arguments: '{"seconds":0}' },
            ],
          )
          agent.provider.stub_response("Both done.")
          agent
        end

        # External iteration runs the stream in its own fiber, which a worker thread or fiber cannot write to.
        def stream_events(agent, prompt)
          enumerator = agent.stream(prompt)
          events = []
          loop { events << enumerator.next }
          events
        end

        {
          "Inline" => Riffer::Tools::Runtime::Inline,
          "Threaded" => Riffer::Tools::Runtime::Threaded,
          "Fibers" => Riffer::Tools::Runtime::Fibers,
        }.each do |runtime_name, runtime|
          it "streams each call's start before its done on the #{runtime_name} runtime" do
            events = stream_events(paced_agent(runtime), "Run both")

            ordered = events.grep(Riffer::StreamEvents::ToolCallDone).map(&:call_id).map do |call_id|
              call_done = events.index { |e| e.is_a?(Riffer::StreamEvents::ToolCallDone) && e.call_id == call_id }
              start = events.index { |e| e.is_a?(Riffer::StreamEvents::ToolExecutionStart) && e.call_id == call_id }
              done = events.index { |e| e.is_a?(Riffer::StreamEvents::ToolExecutionDone) && e.call_id == call_id }
              call_done < start && start < done
            end

            expect(ordered).must_equal [true, true]
          end

          it "streams every done event before the next model response on the #{runtime_name} runtime" do
            events = stream_events(paced_agent(runtime), "Run both")
            last_done = events.rindex { |e| e.is_a?(Riffer::StreamEvents::ToolExecutionDone) }

            expect(events.grep(Riffer::StreamEvents::ToolExecutionDone).map(&:call_id)).
              must_equal(runtime == Riffer::Tools::Runtime::Inline ? %w[slow fast] : %w[fast slow])
            expect(last_done).must_be(:<, events.index { |e| e.is_a?(Riffer::StreamEvents::TextDelta) })
          end
        end

        it "streams the pair for an unknown tool" do
          agent = stub_agent("Agent") { model "mock/riffer-1" }.new
          agent.provider.stub_response("", tool_calls: [{ call_id: "c1", name: "missing_tool", arguments: "{}" }])
          agent.provider.stub_response("No such tool.")

          events = agent.stream("Use it").to_a
          done = events.grep(Riffer::StreamEvents::ToolExecutionDone).first

          expect(events.grep(Riffer::StreamEvents::ToolExecutionStart).map(&:call_id)).must_equal ["c1"]
          expect([done.call_id, done.error_type]).must_equal ["c1", :unknown_tool]
        end

        it "streams the pair for a pending call run on resume" do
          tool_class = weather_tool_class
          agent = stub_agent("Agent") do
            model "mock/riffer-1"
            uses_tools [tool_class]
          end.new
          agent.provider.stub_response(
            "",
            tool_calls: [{ call_id: "pending_1", name: "weather_tool", arguments: '{"city":"Toronto"}' }],
          )
          agent.provider.stub_response("It is 20 degrees.")
          interrupted = false
          agent.session.on_message do |message|
            next if interrupted || !message.is_a?(Riffer::Messages::Assistant)

            interrupted = true
            throw :riffer_interrupt
          end

          first_events = agent.stream("Weather?").to_a
          resumed_events = agent.stream.to_a

          expect(first_events.grep(Riffer::StreamEvents::ToolExecutionStart)).must_be_empty
          expect(resumed_events.grep(Riffer::StreamEvents::ToolExecutionDone).map(&:call_id)).must_equal ["pending_1"]
        end
      end
    end

    describe "tool timeouts" do
      let(:slow_tool_class) do
        stub_tool("SlowTool") do
          description "A slow tool"
          timeout 0.01

          def call(context:)
            sleep 0.02
            text("done")
          end
        end
      end

      let(:fast_tool_class) do
        stub_tool("FastTool") do
          description "A fast tool"

          def call(context:)
            text("fast result")
          end
        end
      end

      it "times out slow tools" do
        tool_class = slow_tool_class

        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "slow_tool", arguments: "{}" },
          ],
        )
        provider.stub_response("The tool timed out.")

        agent.generate("Run the slow tool")

        tool_message = agent.session.messages.find { |m| m.is_a?(Riffer::Messages::Tool) }

        expect(tool_message.error?).must_equal true
      end

      it "sets error content and error_type for timeout" do
        tool_class = slow_tool_class

        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "slow_tool", arguments: "{}" },
          ],
        )
        provider.stub_response("The tool timed out.")

        agent.generate("Run the slow tool")

        tool_message = agent.session.messages.find { |m| m.is_a?(Riffer::Messages::Tool) }

        expect(tool_message.content).must_match(/timed out/)
        expect(tool_message.error_type).must_equal :timeout_error
      end

      it "uses tool-level timeout in error message" do
        tool_class = slow_tool_class

        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "slow_tool", arguments: "{}" },
          ],
        )
        provider.stub_response("The tool timed out.")

        agent.generate("Run the slow tool")

        tool_message = agent.session.messages.find { |m| m.is_a?(Riffer::Messages::Tool) }

        expect(tool_message.error?).must_equal true
        expect(tool_message.error).must_match(/0\.01 seconds/)
      end

      it "fast tools do not timeout" do
        tool_class = fast_tool_class

        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools [tool_class]
        end

        agent = agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "fast_tool", arguments: "{}" },
          ],
        )
        provider.stub_response("The tool ran successfully.")

        agent.generate("Run the fast tool")

        tool_message = agent.session.messages.find { |m| m.is_a?(Riffer::Messages::Tool) }

        expect(tool_message.error?).must_equal false
        expect(tool_message.content).must_equal "fast result"
      end
    end

    describe "with lambda-based tools" do
      it "evaluates lambda at resolution time" do
        tool_class = weather_tool_class
        call_count = 0

        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools lambda {
            call_count += 1
            [tool_class]
          }
        end

        agent = agent_class.new
        agent.generate("Hello")

        expect(call_count).must_be :>, 0
      end

      it "passes context to lambda when it accepts a parameter" do
        tool_class = weather_tool_class
        received_context = nil

        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools lambda { |context|
            received_context = context
            [tool_class]
          }
        end

        context = { user_id: 123, admin: true }
        agent = agent_class.new(context: context)
        agent.generate("Hello")

        expect(received_context[:user_id]).must_equal 123
        expect(received_context[:admin]).must_equal true
      end

      it "allows conditional tool resolution based on context" do
        admin_tool_class = stub_tool("AdminTool") do
          description "Admin only tool"
          params {}
          def call(context:)
            text("admin action")
          end
        end

        basic_tool_class = weather_tool_class

        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools lambda { |context|
            tools = [basic_tool_class]
            tools << admin_tool_class if context&.dig(:admin)
            tools
          }
        end

        admin_agent = agent_class.new(context: { admin: true })
        provider = admin_agent.provider
        provider.stub_response("Done")
        admin_agent.generate("Hello")
        admin_tools = provider.calls.last[:tools]

        regular_agent = agent_class.new(context: { admin: false })
        provider2 = regular_agent.provider
        provider2.stub_response("Done")
        regular_agent.generate("Hello")
        regular_tools = provider2.calls.last[:tools]

        expect(admin_tools.length).must_equal 2
        expect(regular_tools.length).must_equal 1
      end

      it "evaluates lambda once per agent instance" do
        tool_class = weather_tool_class
        call_values = []

        agent_class = stub_agent("Agent") do
          model "mock/riffer-1"
          uses_tools lambda { |context|
            call_values << context[:call]
            [tool_class]
          }
        end

        agent_class.new(context: { call: 1 }).generate("Hello")
        agent_class.new(context: { call: 2 }).generate("Hello again")

        expect(call_values).must_equal [1, 2]
      end
    end
  end

  describe "#generate" do
    describe "with model_options" do
      let(:options_agent_class) do
        stub_agent do
          identifier "options-agent"
          model "mock/riffer-1"
          instructions "You are a helpful assistant."
          model_options reasoning: "medium", temperature: 0.7
        end
      end

      it "passes model_options to provider" do
        agent = options_agent_class.new
        provider = agent.provider
        agent.generate("Hello")

        expect(provider.calls.last[:reasoning]).must_equal "medium"
      end

      it "passes all model_options to provider" do
        agent = options_agent_class.new
        provider = agent.provider
        agent.generate("Hello")

        expect(provider.calls.last[:temperature]).must_equal 0.7
      end
    end

    describe "with reasoning" do
      it "threads the level to the provider as riffer_reasoning_level" do
        agent = stub_agent do
          identifier "reasoning-agent"
          model "mock/riffer-1"
          reasoning "low"
        end.new

        options = Riffer::Agent::Run.send(:merged_model_options, agent)

        expect(options[:riffer_reasoning_level]).must_equal :low
      end

      it "keeps model_options alongside the level" do
        agent = stub_agent do
          identifier "reasoning-options-agent"
          model "mock/riffer-1"
          model_options temperature: 0.2
          reasoning :off
        end.new

        options = Riffer::Agent::Run.send(:merged_model_options, agent)

        expect(options).must_equal({ temperature: 0.2, riffer_reasoning_level: :off })
      end

      it "omits riffer_reasoning_level when unset" do
        options = Riffer::Agent::Run.send(:merged_model_options, agent_class.new)

        expect(options.key?(:riffer_reasoning_level)).must_equal false
      end
    end

    describe "with a provider set on the agent" do
      let(:catalog) do
        Riffer::Catalog.new(
          models: {
            "anthropic/riffer-1" => {
              pricing: Riffer::Catalog::Rates.new(input: 3.0, output: 0.0),
              reasoning: { low: { effort: "catalog" } },
            },
            "mock/riffer-1" => { pricing: Riffer::Catalog::Rates.new(input: 100.0, output: 0.0) },
          },
          aliases: {},
        )
      end
      let(:usage) { Riffer::Providers::TokenUsage.new(input_tokens: 1_000_000, output_tokens: 0) }
      let(:provider) { Riffer::Providers::Mock.new(catalog: catalog) }
      let(:agent) do
        stub_agent("TenantAgent") do
          model "anthropic/riffer-1"
          reasoning :low
        end.new(provider: provider)
      end

      before { provider.stub_response("Hi", token_usage: usage) }

      it "prices the run from the model string's catalog entry" do
        expect(agent.generate("Hello").token_usage.cost).must_equal 3.0
      end

      it "prices a streamed run from the model string's catalog entry" do
        done = agent.stream("Hello").grep(Riffer::StreamEvents::TokenUsageDone).first

        expect(done.token_usage.cost).must_equal 3.0
      end

      it "sends the reasoning options from the model string's catalog entry" do
        agent.generate("Hello")

        expect(provider.calls.last.except(:messages, :model, :tools, :tags)).must_equal({ effort: "catalog" })
      end
    end

    describe "with max_steps" do
      let(:tool_class) do
        stub_tool("MaxStepsTool") do
          description "Simple tool"
          def call(context:)
            text("done")
          end
        end
      end

      it "runs unlimited steps when max_steps is nil" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          max_steps nil
          uses_tools [tc]
        end

        agent = custom_agent_class.new
        provider = agent.provider
        3.times { provider.stub_response("", tool_calls: [{ name: "max_steps_tool", arguments: "{}" }]) }
        provider.stub_response("Final answer")

        agent.generate("Do stuff")

        expect(provider.calls.length).must_equal 4
      end

      it "limits LLM calls when max_steps is set" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          max_steps 2
          uses_tools [tc]
        end

        agent = custom_agent_class.new
        provider = agent.provider
        3.times { provider.stub_response("", tool_calls: [{ name: "max_steps_tool", arguments: "{}" }]) }
        provider.stub_response("Final answer")

        agent.generate("Do stuff")

        expect(provider.calls.length).must_equal 2
      end

      it "returns last assistant response content when limit is reached" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          max_steps 1
          uses_tools [tc]
        end

        agent = custom_agent_class.new
        provider = agent.provider
        provider.stub_response("I need a tool", tool_calls: [{ name: "max_steps_tool", arguments: "{}" }])

        result = agent.generate("Do stuff")

        expect(result.content).must_equal "I need a tool"
      end

      it "sets the outcome reason to :max_steps when limit is reached" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          max_steps 1
          uses_tools [tc]
        end

        agent = custom_agent_class.new
        provider = agent.provider
        provider.stub_response("", tool_calls: [{ name: "max_steps_tool", arguments: "{}" }])

        result = agent.generate("Do stuff")

        expect([result.outcome.reason, result.outcome.detail]).must_equal [:max_steps, nil]
      end
    end

    describe "with mock provider" do
      it "returns a Response object" do
        agent = agent_class.new
        result = agent.generate("What is the weather?")

        expect(result).must_be_instance_of Riffer::Agent::Response
      end

      it "adds system message to messages when instructions are provided" do
        agent = agent_class.new
        agent.generate("Hello")
        system_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::System) }

        expect(system_message).wont_be_nil
      end

      it "adds user message to messages" do
        agent = agent_class.new
        agent.generate("Hello")
        user_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::User) }

        expect(user_message).wont_be_nil
      end

      it "adds assistant message to messages" do
        agent = agent_class.new
        agent.generate("Hello")
        assistant_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::Assistant) }

        expect(assistant_message).wont_be_nil
      end

      it "returns the content of the final assistant message" do
        agent = agent_class.new
        result = agent.generate("Hello")

        expect(result.content).must_be_instance_of String
      end
    end
  end

  describe "#stream" do
    describe "with model_options" do
      let(:options_agent_class) do
        stub_agent do
          identifier "options-stream-agent"
          model "mock/riffer-1"
          instructions "You are a helpful assistant."
          model_options reasoning: "high", temperature: 0.5
        end
      end

      it "passes model_options to provider" do
        agent = options_agent_class.new
        provider = agent.provider
        agent.stream("Hello").each { |_| }

        expect(provider.calls.last[:reasoning]).must_equal "high"
      end

      it "passes all model_options to provider" do
        agent = options_agent_class.new
        provider = agent.provider
        agent.stream("Hello").each { |_| }

        expect(provider.calls.last[:temperature]).must_equal 0.5
      end
    end

    describe "with max_steps" do
      let(:tool_class) do
        stub_tool("StreamMaxStepsTool") do
          description "Simple tool"
          def call(context:)
            text("done")
          end
        end
      end

      it "limits LLM calls when max_steps is set" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          max_steps 2
          uses_tools [tc]
        end

        agent = custom_agent_class.new
        provider = agent.provider
        3.times { provider.stub_response("", tool_calls: [{ name: "stream_max_steps_tool", arguments: "{}" }]) }
        provider.stub_response("Final answer")

        agent.stream("Do stuff").each { |_| }

        expect(provider.calls.length).must_equal 2
      end

      it "emits Interrupt event with :max_steps reason when limit is reached" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          max_steps 1
          uses_tools [tc]
        end

        agent = custom_agent_class.new
        provider = agent.provider
        provider.stub_response("", tool_calls: [{ name: "stream_max_steps_tool", arguments: "{}" }])

        events = agent.stream("Do stuff").to_a
        interrupt_event = events.find { |e| e.is_a?(Riffer::StreamEvents::Interrupt) }

        expect(interrupt_event).wont_be_nil
        expect(interrupt_event.reason).must_equal :max_steps
      end

      it "does not emit Interrupt event when limit is not reached" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          max_steps 10
          uses_tools [tc]
        end

        agent = custom_agent_class.new
        provider = agent.provider
        provider.stub_response("", tool_calls: [{ name: "stream_max_steps_tool", arguments: "{}" }])
        provider.stub_response("Final answer")

        events = agent.stream("Do stuff").to_a
        interrupt_event = events.find { |e| e.is_a?(Riffer::StreamEvents::Interrupt) }

        expect(interrupt_event).must_be_nil
      end
    end

    describe "with mock provider" do
      it "returns an enumerator" do
        agent = agent_class.new
        result = agent.stream("What is the weather?")

        expect(result).must_be_instance_of Enumerator
      end

      it "yields stream events" do
        agent = agent_class.new
        chunks = agent.stream("Hello").to_a

        expect(chunks).wont_be_empty
      end

      it "yields TextDelta events" do
        agent = agent_class.new
        events = agent.stream("Hello").to_a
        text_deltas = events.grep(Riffer::StreamEvents::TextDelta)

        expect(text_deltas).wont_be_empty
      end

      it "yields a TextDone event" do
        agent = agent_class.new
        events = agent.stream("Hello").to_a
        text_done = events.find { |e| e.is_a?(Riffer::StreamEvents::TextDone) }

        expect(text_done).wont_be_nil
      end

      it "keeps the content of TextDone when it differs from the deltas" do
        agent = agent_class.new
        agent.provider.stub_response("Hello world")
        agent.stream("Hello").each { |_| }

        expect(agent.session.messages.last.parts).must_equal [Riffer::Messages::Assistant::TextPart.new("Hello world")]
      end
    end

    describe "building parts from events" do
      let(:reasoning) { Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: "Thinking", format: "mock-v1") }
      let(:search) do
        Riffer::Messages::Assistant::ServerToolPart.new(name: "web_search", kind: :call, data: "{}", format: "mock-v1")
      end

      def stream_with(events)
        agent = agent_class.new
        agent.provider.define_singleton_method(:stream_text) { |**| events.each }
        agent.stream("Hello").each { |_| }
        agent.session.messages.last
      end

      it "keeps the order of text, server tool and reasoning parts" do
        message = stream_with(
          [
            Riffer::StreamEvents::TextDelta.new("Let me "),
            Riffer::StreamEvents::TextDelta.new("check."),
            Riffer::StreamEvents::ServerToolDone.new(search),
            Riffer::StreamEvents::ReasoningDone.new(reasoning),
            Riffer::StreamEvents::TextDelta.new("4.0.9"),
            Riffer::StreamEvents::TextDone.new("Let me check.4.0.9"),
          ],
        )

        expect(message.parts).must_equal [
          Riffer::Messages::Assistant::TextPart.new("Let me check."),
          search,
          reasoning,
          Riffer::Messages::Assistant::TextPart.new("4.0.9"),
        ]
      end

      it "adds the TextDone text at the end when no delta arrived" do
        message = stream_with(
          [Riffer::StreamEvents::ReasoningDone.new(reasoning), Riffer::StreamEvents::TextDone.new("42")],
        )

        expect(message.parts).must_equal [reasoning, Riffer::Messages::Assistant::TextPart.new("42")]
      end

      it "puts a TextDone that differs from the deltas where the text began" do
        message = stream_with(
          [
            Riffer::StreamEvents::TextDelta.new("4"),
            Riffer::StreamEvents::ReasoningDone.new(reasoning),
            Riffer::StreamEvents::TextDelta.new("2"),
            Riffer::StreamEvents::TextDone.new("forty-two"),
          ],
        )

        expect(message.parts).must_equal [Riffer::Messages::Assistant::TextPart.new("forty-two"), reasoning]
      end

      it "ends a text part at a tool call" do
        message = stream_with(
          [
            Riffer::StreamEvents::TextDelta.new("Checking."),
            Riffer::StreamEvents::ToolCallDone.new(item_id: "c1", call_id: "c1", name: "search", arguments: "{}"),
          ],
        )

        expect(message.parts.map(&:class)).must_equal [
          Riffer::Messages::Assistant::TextPart,
          Riffer::Messages::Assistant::ToolCall,
        ]
      end

      it "adds system message to messages when instructions are provided" do
        agent = agent_class.new
        agent.stream("Hello").each { |_| }
        system_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::System) }

        expect(system_message).wont_be_nil
      end

      it "adds user message to messages" do
        agent = agent_class.new
        agent.stream("Hello").each { |_| }
        user_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::User) }

        expect(user_message).wont_be_nil
      end

      it "adds assistant message to messages" do
        agent = agent_class.new
        agent.stream("Hello").each { |_| }
        assistant_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::Assistant) }

        expect(assistant_message).wont_be_nil
      end

      it "accumulates content from TextDelta events" do
        agent = agent_class.new
        agent.stream("Hello").each { |_| }
        assistant_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::Assistant) }

        expect(assistant_message.content).wont_be_empty
      end
    end
  end

  describe "#generate with files" do
    it "attaches files to user message" do
      agent = agent_class.new
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png")
      agent.generate("Describe this", files: [file])
      user_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::User) }

      expect(user_message.files.length).must_equal 1
    end

    it "converts file hashes to FilePart objects" do
      agent = agent_class.new
      agent.generate("Describe this", files: [{ data: "aGVsbG8=", media_type: "image/png" }])
      user_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::User) }

      expect(user_message.files.first).must_be_instance_of Riffer::Messages::User::FilePart
    end

    it "defaults to empty files when not provided" do
      agent = agent_class.new
      agent.generate("Hello")
      user_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::User) }

      expect(user_message.files).must_equal []
    end

    it "raises when files: is provided without a prompt" do
      agent = agent_class.new
      error = expect do
        agent.generate(nil, files: [{ data: "aGVsbG8=", media_type: "image/png" }])
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/files: requires a prompt/)
    end
  end

  describe "#stream with files" do
    it "attaches files to user message" do
      agent = agent_class.new
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png")
      agent.stream("Describe this", files: [file]).each { |_| }
      user_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::User) }

      expect(user_message.files.length).must_equal 1
    end

    it "converts file hashes to FilePart objects" do
      agent = agent_class.new
      agent.stream("Describe this", files: [{ data: "aGVsbG8=", media_type: "image/png" }]).each { |_| }
      user_message = agent.session.messages.find { |msg| msg.is_a?(Riffer::Messages::User) }

      expect(user_message.files.first).must_be_instance_of Riffer::Messages::User::FilePart
    end
  end

  describe "file downloads" do
    let(:download_batches) { [] }
    let(:downloader) do
      batches = download_batches
      lambda do |files|
        batches << files
        files.map { |file| "bytes of #{file.url}" }
      end
    end

    let(:pdf_url) { "https://example.com/report.pdf" }
    let(:pdf) { Riffer::Messages::User::FilePart.from_url(pdf_url) }
    let(:image) { Riffer::Messages::User::FilePart.from_url("https://example.com/photo.png") }

    before do
      Riffer.config.files.allow_downloads = true
      Riffer.config.files.downloader = downloader
    end

    after do
      Riffer.config.files.allow_downloads = false
      Riffer.config.files.downloader = Riffer::Files::Downloader.new
    end

    def build_agent(klass = agent_class, delivery: :bytes)
      agent = klass.new
      agent.provider.define_singleton_method(:file_delivery) { |file| file.image? ? :url : delivery }
      agent
    end

    it "downloads only the files that need bytes, in one batch" do
      inline = Riffer::Messages::User::FilePart.new(bytes: "inline", media_type: "text/plain")
      second_pdf = Riffer::Messages::User::FilePart.from_url("https://example.com/other.pdf")
      build_agent.generate("Read these", files: [image, pdf, inline, second_pdf])

      expect(download_batches).must_equal [[pdf, second_pdf]]
    end

    it "stores raw bytes for a provider that sends bytes" do
      build_agent.generate("Read this", files: [pdf])

      expect(pdf.data_bytes).must_equal "bytes of #{pdf_url}"
    end

    it "stores base64 for a provider that sends base64" do
      build_agent(delivery: :base64).generate("Read this", files: [pdf])

      expect(pdf.data).must_equal Base64.strict_encode64("bytes of #{pdf_url}")
    end

    it "reuses downloaded bytes when a base64 provider gets the same file" do
      build_agent.generate("Read this", files: [pdf])
      build_agent(delivery: :base64).generate("Read this", files: [pdf])

      expect(download_batches.length).must_equal 1
      expect(pdf.data).must_equal Base64.strict_encode64(pdf.data_bytes)
    end

    it "downloads while streaming" do
      build_agent.stream("Read this", files: [pdf]).each { |_| }

      expect(download_batches).must_equal [[pdf]]
    end

    it "downloads once per run, not once per step" do
      tool_class = stub_tool("DownloadsTool") do
        description "Does nothing"
        def call(context:)
          text("done")
        end
      end
      klass = stub_agent("Agent") do
        model "mock/riffer-1"
        uses_tools [tool_class]
      end
      agent = build_agent(klass)
      agent.provider.stub_response("", tool_calls: [{ name: "downloads_tool", arguments: "{}" }])
      agent.provider.stub_response("Done")
      agent.generate("Read this", files: [pdf])

      expect(agent.provider.calls.length).must_equal 2
      expect(download_batches.length).must_equal 1
    end

    it "skips files that already hold their bytes on a later run" do
      agent = build_agent
      agent.generate("Read this", files: [pdf])
      agent.generate("And again")

      expect(download_batches.length).must_equal 1
    end

    it "doesn't call the downloader when no file needs bytes" do
      build_agent.generate("Look", files: [image])

      expect(download_batches).must_be_empty
    end

    describe "a file loaded without its content" do
      let(:stored) { { "report.pdf" => "stored pdf", "photo.png" => "stored png" } }
      let(:downloader) do
        batches = download_batches
        store = stored
        lambda do |files|
          batches << files
          files.map { |file| store.fetch(file.filename) }
        end
      end

      def reload(bytes:, media_type:, filename:)
        file = Riffer::Messages::User::FilePart.new(bytes: bytes, media_type: media_type, filename: filename)
        Riffer::Messages::Base.from_hash(Riffer::Messages::User.new("Read this", files: [file]).to_h).files.first
      end

      def record_sent_files(agent)
        sent = []
        agent.provider.define_singleton_method(:build_request_params) do |request|
          files = request.messages.grep(Riffer::Messages::User).flat_map(&:files)
          sent.concat(files.map { |file| { inline: file.inline_data?, data: file.data } })
          super(request)
        end
        sent
      end

      %i[bytes base64].each do |delivery|
        it "goes to the downloader and its bytes reach a #{delivery} provider" do
          loaded = reload(bytes: "stored pdf", media_type: "application/pdf", filename: "report.pdf")
          agent = build_agent(delivery: delivery)
          sent = record_sent_files(agent)
          agent.generate("Read this", files: [loaded])

          expect(download_batches).must_equal [[loaded]]
          expect(sent).must_equal [{ inline: true, data: Base64.strict_encode64("stored pdf") }]
        end
      end

      it "goes to the downloader and is sent inline to a provider that takes urls" do
        loaded = reload(bytes: "stored png", media_type: "image/png", filename: "photo.png")
        agent = build_agent
        sent = record_sent_files(agent)
        agent.generate("Look", files: [loaded])

        expect(download_batches).must_equal [[loaded]]
        expect(sent).must_equal [{ inline: true, data: Base64.strict_encode64("stored png") }]
      end
    end

    it "raises Riffer::FileDownloadsDisabledError when allow_downloads is false and a file needs bytes" do
      Riffer.config.files.allow_downloads = false

      expect { build_agent.generate("Read this", files: [pdf]) }.must_raise Riffer::FileDownloadsDisabledError
      expect(download_batches).must_be_empty
    end

    it "sends a url file without downloads when allow_downloads is false" do
      Riffer.config.files.allow_downloads = false
      response = build_agent.generate("Look", files: [image])

      expect(response.outcome.reason).must_equal :completed
    end

    it "lets a downloader error reach the caller unchanged" do
      Riffer.config.files.downloader = ->(_files) { raise IOError, "bucket offline" }
      error = expect { build_agent.generate("Read this", files: [pdf]) }.must_raise IOError

      expect(error.message).must_equal "bucket offline"
    end

    it "runs the :before guardrails before downloading" do
      swap = Class.new(Riffer::Guardrail) do
        def process_input(messages, context:)
          signed = Riffer::Messages::User::FilePart.from_url("https://example.com/signed.pdf")
          transform(messages.map { |m| Riffer::Messages::User.new(m.content, files: [signed]) })
        end
      end
      klass = stub_agent("Agent") { model "mock/riffer-1" }
      klass.guardrail(:before, with: swap)
      build_agent(klass).generate("Read this", files: [pdf])

      expect(download_batches.flatten.map(&:url)).must_equal ["https://example.com/signed.pdf"]
    end

    describe "the :after_files_download guardrails" do
      let(:checksum_guardrail_class) do
        Class.new(Riffer::Guardrail) do
          def process_downloaded_files(messages, context:)
            files = messages.grep(Riffer::Messages::User).flat_map(&:files)
            bad = files.find { |f| f.sha256 && f.data_bytes && Digest::SHA256.hexdigest(f.data_bytes) != f.sha256 }
            bad ? block("checksum mismatch") : pass(messages)
          end
        end
      end

      let(:transform_guardrail_class) do
        Class.new(Riffer::Guardrail) do
          def process_downloaded_files(messages, context:)
            transform(messages.map { |m| Riffer::Messages::User.new("[scanned] #{m.content}", files: m.files) })
          end
        end
      end

      def agent_with(phase_guardrail)
        klass = Class.new(Riffer::Agent) { model "mock/riffer-1" }
        klass.guardrail(:after_files_download, with: phase_guardrail)
        build_agent(klass)
      end

      it "sees the downloaded bytes and passes" do
        sha256 = Digest::SHA256.hexdigest("bytes of #{pdf_url}")
        file = Riffer::Messages::User::FilePart.from_url(pdf_url, sha256: sha256)
        response = agent_with(checksum_guardrail_class).generate("Read this", files: [file])

        expect(response.outcome.reason).must_equal :completed
      end

      it "blocks the run before the provider is called" do
        file = Riffer::Messages::User::FilePart.from_url(pdf_url, sha256: Digest::SHA256.hexdigest("something else"))
        agent = agent_with(checksum_guardrail_class)
        response = agent.generate("Read this", files: [file])

        expect(response.outcome.reason).must_equal :guardrail_blocked
        expect(response.tripwire.phase).must_equal :after_files_download
        expect(response.tripwire.reason).must_equal "checksum mismatch"
        expect(agent.provider.calls).must_be_empty
      end

      it "runs when nothing was downloaded" do
        file = Riffer::Messages::User::FilePart.new(bytes: "inline", media_type: "text/plain",
                                                    sha256: Digest::SHA256.hexdigest("something else"),)
        response = agent_with(checksum_guardrail_class).generate("Read this", files: [file])

        expect(download_batches).must_be_empty
        expect(response.outcome.reason).must_equal :guardrail_blocked
      end

      it "records a transform as a modification on the session's messages" do
        agent = agent_with(transform_guardrail_class)
        response = agent.generate("Read this", files: [pdf])
        modification = response.modifications.find { |m| m.phase == :after_files_download }

        expect(modification.guardrail).must_equal transform_guardrail_class
        expect(modification.message_indices).must_equal [0]
        expect(agent.session.messages.first.content).must_equal "[scanned] Read this"
      end

      it "emits GuardrailModification and GuardrailTripwire events when streaming" do
        events = agent_with(transform_guardrail_class).stream("Read this", files: [pdf]).to_a
        modification = events.grep(Riffer::StreamEvents::GuardrailModification).first

        expect(modification.phase).must_equal :after_files_download

        file = Riffer::Messages::User::FilePart.from_url(pdf_url, sha256: Digest::SHA256.hexdigest("something else"))
        events = agent_with(checksum_guardrail_class).stream("Read this", files: [file]).to_a

        expect(events.grep(Riffer::StreamEvents::GuardrailTripwire).first.phase).must_equal :after_files_download
      end
    end

    describe "tracing" do
      before do
        skip "opentelemetry is not bundled" unless OTEL_SDK_AVAILABLE
        Riffer.config.tracing.enabled = true
        @exporter = install_in_memory_tracer_provider
      end

      after do
        Riffer.config.tracing.enabled = true
        Riffer.config.tracing.backend = nil
      end

      def download_span
        @exporter.finished_spans.find { |span| span.name == "download_files" }
      end

      it "downloads inside an internal download_files span under invoke_agent" do
        second_pdf = Riffer::Messages::User::FilePart.from_url("https://example.com/other.pdf")
        build_agent.generate("Read these", files: [pdf, second_pdf], tags: { team: "growth" })
        run_span = @exporter.finished_spans.find { |span| span.name.start_with?("invoke_agent") }

        expect(download_span.kind).must_equal :internal
        expect(download_span.attributes["riffer.files.count"]).must_equal 2
        expect(download_span.attributes["riffer.tag.team"]).must_equal "growth"
        expect(download_span.parent_span_id).must_equal run_span.span_id
      end

      it "records error.type when the downloader raises" do
        Riffer.config.files.downloader = ->(_files) { raise Riffer::FileDownloadError, "nope" }

        expect { build_agent.generate("Read this", files: [pdf]) }.must_raise Riffer::FileDownloadError

        expect(download_span.attributes["error.type"]).must_equal "Riffer::FileDownloadError"
      end

      it "emits no download_files span when nothing is downloaded" do
        build_agent.generate("Look", files: [image])

        expect(download_span).must_be_nil
      end
    end
  end

  describe "dynamic model selection" do
    it "resolves lambda for generate" do
      dynamic_agent_class = stub_agent("DynamicAgent") do
        model -> { "mock/riffer-1" }
      end

      result = dynamic_agent_class.generate("Hello")

      expect(result).must_be_instance_of Riffer::Agent::Response
    end

    it "resolves lambda for stream" do
      dynamic_agent_class = stub_agent("DynamicAgent") do
        model -> { "mock/riffer-1" }
      end

      events = dynamic_agent_class.stream("Hello").to_a

      expect(events).wont_be_empty
    end

    it "uses resolved model for provider lookup" do
      dynamic_agent_class = stub_agent("DynamicAgent") do
        model -> { "mock/riffer-1" }
      end

      agent = dynamic_agent_class.new
      provider = agent.provider
      agent.generate("Hello")

      expect(provider).must_be_instance_of Riffer::Providers::Mock
    end

    it "evaluates the model lambda once per agent instance" do
      call_count = 0
      dynamic_agent_class = stub_agent("DynamicAgent") do
        model lambda {
          call_count += 1
          "mock/riffer-1"
        }
      end

      dynamic_agent_class.new
      dynamic_agent_class.new

      expect(call_count).must_equal 2
    end

    it "resolves model per agent instance based on context" do
      models_used = []
      dynamic_agent_class = stub_agent("DynamicAgent") do
        model lambda { |context|
          model = context&.dig(:premium) ? "mock/riffer-premium" : "mock/riffer-basic"
          models_used << model
          model
        }
      end

      dynamic_agent_class.new(context: { premium: false }).generate("Hello")
      dynamic_agent_class.new(context: { premium: true }).generate("Hello")

      expect(models_used).must_equal ["mock/riffer-basic", "mock/riffer-premium"]
    end

    it "passes resolved model name to provider" do
      dynamic_agent_class = stub_agent("DynamicAgent") do
        model -> { "mock/my-model" }
      end

      agent = dynamic_agent_class.new
      provider = agent.provider
      agent.generate("Hello")

      expect(provider.calls.last[:model]).must_equal "my-model"
    end

    it "raises on invalid lambda return without slash" do
      dynamic_agent_class = stub_agent("DynamicAgent") do
        model -> { "invalid-format" }
      end

      error = expect { dynamic_agent_class.new }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/Invalid model string: invalid-format/)
    end

    it "raises on nil lambda return" do
      value = nil
      dynamic_agent_class = stub_agent("DynamicAgent") do
        model -> { value }
      end

      error = expect { dynamic_agent_class.new }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/Invalid model string/)
    end

    it "static string still works" do
      static_agent_class = stub_agent("StaticAgent") do
        model "mock/riffer-1"
      end

      result = static_agent_class.generate("Hello")

      expect(result).must_be_instance_of Riffer::Agent::Response
    end
  end

  describe "message emit with #generate" do
    describe "on simple generate" do
      let(:emitted) { [] }
      let(:agent) do
        a = agent_class.new
        a.session.on_message { |msg| emitted << msg }
        a.generate("Hello")
        a
      end

      it "emits one message" do
        agent

        expect(emitted.length).must_equal 1
      end

      it "emits an assistant message" do
        agent

        expect(emitted.first).must_be_instance_of Riffer::Messages::Assistant
      end
    end

    describe "during tool use" do
      let(:tool_class) do
        stub_tool("EmitWeatherTool") do
          description "Gets the weather"
          params do
            required :city, :string
          end
          def call(context:, city:)
            text("Weather in #{city}: 20 degrees")
          end
        end
      end

      let(:emitted) { [] }
      let(:agent) do
        tc = tool_class
        agent_with_tools = stub_agent("AgentWithTools") do
          model "mock/riffer-1"
          uses_tools [tc]
        end

        a = agent_with_tools.new
        a.provider.stub_response(
          "",
          tool_calls: [
            { name: "emit_weather_tool", arguments: '{"city":"Toronto"}' },
          ],
        )
        a.provider.stub_response("The weather is nice!")

        a.session.on_message { |msg| emitted << msg }
        a.generate("What's the weather?")
        a
      end

      it "emits three messages" do
        agent

        expect(emitted.length).must_equal 3
      end

      it "emits assistant with tool_calls first" do
        agent

        expect(emitted[0]).must_be_instance_of Riffer::Messages::Assistant
      end

      it "includes tool_calls in first assistant message" do
        agent

        expect(emitted[0].tool_calls).wont_be_empty
      end

      it "emits tool message second" do
        agent

        expect(emitted[1]).must_be_instance_of Riffer::Messages::Tool
      end

      it "emits final assistant message third" do
        agent

        expect(emitted[2]).must_be_instance_of Riffer::Messages::Assistant
      end
    end

    describe "when tool fails" do
      let(:tool_class) do
        stub_tool("FailingTool") do
          description "A failing tool"
          params do
            required :value, :string
          end
          def call(context:, value:)
            raise "Something went wrong"
          end
        end
      end

      let(:emitted) { [] }
      let(:tool_message) do
        tc = tool_class
        agent_with_tools = stub_agent("AgentWithTools") do
          model "mock/riffer-1"
          uses_tools [tc]
        end

        agent = agent_with_tools.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "failing_tool", arguments: '{"value":"test"}' },
          ],
        )
        provider.stub_response("Tool failed.")

        agent.session.on_message { |msg| emitted << msg }
        agent.generate("Call tool")

        emitted.find { |m| m.is_a?(Riffer::Messages::Tool) }
      end

      it "emits tool message with error flag" do
        expect(tool_message.error?).must_equal true
      end

      it "emits tool message with unhandled_error type" do
        expect(tool_message.error_type).must_equal :unhandled_error
      end
    end
  end

  describe "interruptible callbacks with #generate" do
    it "returns response with an :interrupted outcome" do
      agent = agent_class.new
      agent.session.on_message { |_msg| throw :riffer_interrupt }
      result = agent.generate("Hello")

      expect(result.outcome.reason).must_equal :interrupted
    end

    it "returns accumulated content" do
      agent = agent_class.new
      agent.session.on_message { |_msg| throw :riffer_interrupt }
      result = agent.generate("Hello")

      expect(result.content).must_be_instance_of String
    end

    it "captures interrupt reason" do
      agent = agent_class.new
      agent.session.on_message { |_msg| throw :riffer_interrupt, "needs approval" }
      result = agent.generate("Hello")

      expect(result.outcome.reason).must_equal :interrupted
      expect(result.outcome.detail).must_equal "needs approval"
    end

    it "returns nil outcome detail when no reason given" do
      agent = agent_class.new
      agent.session.on_message { |_msg| throw :riffer_interrupt }
      result = agent.generate("Hello")

      expect(result.outcome.detail).must_be_nil
    end

    describe "throw during tool execution" do
      let(:tool_class) do
        stub_tool("InterruptPartialTool") do
          description "Simple tool"
          def call(context:)
            text("done")
          end
        end
      end

      describe "from a tool result callback" do
        let(:runs) { Hash.new(0) }

        let(:agent) do
          counts = runs
          send_invoice = stub_tool("SendInvoice") do
            description "Sends an invoice"
            params do
              required :invoice, :string
            end
            define_method(:call) do |context:, invoice:|
              counts[invoice] += 1
              text("sent #{invoice}")
            end
          end
          agent = stub_agent("CustomAgent") do
            model "mock/riffer-1"
            uses_tools [send_invoice]
          end.new
          agent.provider.stub_response(
            "",
            tool_calls: [
              { name: "send_invoice", arguments: '{"invoice":"a"}' },
              { name: "send_invoice", arguments: '{"invoice":"b"}' },
            ],
          )
          agent.provider.stub_response("Both sent")
          agent
        end

        it "runs each tool call once across an interrupt and a resume" do
          agent.session.on_message { |msg| agent.interrupt!("review") if msg.is_a?(Riffer::Messages::Tool) }

          interrupted = agent.generate("Send both invoices")
          resumed = agent.generate

          expect([interrupted.outcome.reason, resumed.outcome.reason, runs]).
            must_equal [:interrupted, :completed, { "a" => 1, "b" => 1 }]
        end

        it "runs each tool call once across an interrupt and a resume with #stream" do
          agent.session.on_message { |msg| agent.interrupt!("review") if msg.is_a?(Riffer::Messages::Tool) }

          interrupted = agent.stream("Send both invoices").to_a.grep(Riffer::StreamEvents::Interrupt)
          resumed = agent.stream.to_a.grep(Riffer::StreamEvents::Interrupt)

          expect([interrupted.map(&:reason), resumed, runs]).must_equal [["review"], [], { "a" => 1, "b" => 1 }]
        end

        it "records every result and keeps the first interrupt reason" do
          agent.session.on_message { |msg| agent.interrupt!(msg.content) if msg.is_a?(Riffer::Messages::Tool) }

          result = agent.generate("Send both invoices")
          tool_contents = agent.session.messages.grep(Riffer::Messages::Tool).map(&:content)

          expect([result.outcome.detail, tool_contents]).must_equal ["sent a", ["sent a", "sent b"]]
        end

        it "fires on_message for every result before honouring an interrupt without a reason" do
          persisted = []
          agent.session.on_message { |msg| persisted << msg.content if msg.is_a?(Riffer::Messages::Tool) }
          agent.session.on_message { |msg| agent.interrupt! if msg.is_a?(Riffer::Messages::Tool) }

          result = agent.generate("Send both invoices")

          expect([result.outcome.reason, result.outcome.detail, persisted]).
            must_equal [:interrupted, nil, ["sent a", "sent b"]]
        end
      end

      it "resumes all pending tools when interrupt fires on assistant callback" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          uses_tools [tc]
        end

        agent = custom_agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "interrupt_partial_tool", arguments: "{}" },
            { name: "interrupt_partial_tool", arguments: "{}" },
          ],
        )
        provider.stub_response("Done!")

        interrupted_once = false
        agent.session.on_message do |msg|
          if msg.is_a?(Riffer::Messages::Assistant) && !interrupted_once
            interrupted_once = true
            throw :riffer_interrupt
          end
        end

        result = agent.generate("Call tools")

        expect(result.outcome.reason).must_equal :interrupted
        tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

        expect(tool_messages.length).must_equal 0

        result = agent.generate("Continue")

        expect(result.outcome.reason).must_equal :completed
        tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

        expect(tool_messages.length).must_equal 2
      end
    end

    describe "multiple callbacks where later one throws" do
      it "earlier callbacks still fire" do
        agent = agent_class.new
        first_called = false
        agent.session.on_message { |_msg| first_called = true }
        agent.session.on_message { |_msg| throw :riffer_interrupt }
        agent.generate("Hello")

        expect(first_called).must_equal true
      end
    end

    describe "#interrupt!" do
      it "interrupts the agent loop" do
        agent = agent_class.new
        agent.session.on_message { |_msg| agent.interrupt! }
        result = agent.generate("Hello")

        expect(result.outcome.reason).must_equal :interrupted
      end

      it "passes reason to the outcome detail" do
        agent = agent_class.new
        agent.session.on_message { |_msg| agent.interrupt!(:needs_approval) }
        result = agent.generate("Hello")

        expect(result.outcome.detail).must_equal "needs_approval"
      end

      it "defaults reason to nil" do
        agent = agent_class.new
        agent.session.on_message { |_msg| agent.interrupt! }
        result = agent.generate("Hello")

        expect(result.outcome.detail).must_be_nil
      end
    end
  end

  describe "resume via generate" do
    it "re-enters loop without prior interruption" do
      agent = agent_class.new
      agent.generate("Hello")
      result = agent.generate("Continue")

      expect(result).must_be_instance_of Riffer::Agent::Response
      expect(result.outcome.reason).must_equal :completed
    end

    it "returns a Response" do
      agent = agent_class.new
      interrupted_once = false
      agent.session.on_message do |_msg|
        unless interrupted_once
          interrupted_once = true
          throw :riffer_interrupt
        end
      end
      agent.generate("Hello")
      result = agent.generate("Continue")

      expect(result).must_be_instance_of Riffer::Agent::Response
    end

    it "returns non-interrupted response on successful resume" do
      agent = agent_class.new
      interrupted_once = false
      agent.session.on_message do |_msg|
        unless interrupted_once
          interrupted_once = true
          throw :riffer_interrupt
        end
      end
      agent.generate("Hello")
      result = agent.generate("Continue")

      expect(result.outcome.reason).must_equal :completed
    end

    it "returns a :completed outcome on successful resume" do
      agent = agent_class.new
      interrupted_once = false
      agent.session.on_message do |_msg|
        unless interrupted_once
          interrupted_once = true
          throw :riffer_interrupt, "needs approval"
        end
      end
      agent.generate("Hello")
      result = agent.generate("Continue")

      expect([result.outcome.reason, result.outcome.detail]).must_equal [:completed, nil]
    end

    it "preserves messages from original generate" do
      agent = agent_class.new
      interrupted_once = false
      agent.session.on_message do |_msg|
        unless interrupted_once
          interrupted_once = true
          throw :riffer_interrupt
        end
      end
      agent.generate("Hello")
      messages_before = agent.session.messages.length
      agent.generate("Continue")

      expect(agent.session.messages.length).must_be :>, messages_before
    end

    it "does not duplicate system message" do
      agent = agent_class.new
      interrupted_once = false
      agent.session.on_message do |_msg|
        unless interrupted_once
          interrupted_once = true
          throw :riffer_interrupt
        end
      end
      agent.generate("Hello")
      agent.generate("Continue")
      system_messages = agent.session.messages.grep(Riffer::Messages::System)

      expect(system_messages.length).must_equal 1
    end

    describe "with tools" do
      let(:tool_class) do
        stub_tool("ResumeWeatherTool") do
          description "Gets the weather"
          params do
            required :city, :string
          end
          def call(context:, city:)
            text("Weather in #{city}: 20 degrees")
          end
        end
      end

      it "completes tool loop after resume" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          uses_tools [tc]
        end

        agent = custom_agent_class.new
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "resume_weather_tool", arguments: '{"city":"Toronto"}' },
          ],
        )
        provider.stub_response("The weather is nice!")

        interrupted_once = false
        agent.session.on_message do |msg|
          if msg.is_a?(Riffer::Messages::Tool) && !interrupted_once
            interrupted_once = true
            throw :riffer_interrupt
          end
        end

        result = agent.generate("What's the weather?")

        expect(result.outcome.reason).must_equal :interrupted

        result = agent.generate("Continue")

        expect(result.outcome.reason).must_equal :completed
        expect(result.content).must_equal "The weather is nice!"
      end
    end

    describe "with a seeded session" do
      it "resumes from a session constructed with persisted messages" do
        messages = [
          Riffer::Messages::System.new("You are a helpful assistant."),
          Riffer::Messages::User.new("Hello"),
          Riffer::Messages::Assistant.new("Hi there!"),
        ]
        agent = agent_class.new(session: Riffer::Agent::Session.new(messages: messages))
        result = agent.generate

        expect(result).must_be_instance_of Riffer::Agent::Response
      end

      it "runs the loop without a prompt when the session already has the last user message" do
        agent = agent_class.new(session: Riffer::Agent::Session.new(messages: [Riffer::Messages::User.new("Hello")]))
        result = agent.generate

        expect(result.outcome.reason).must_equal :completed
      end

      it "accepts a new prompt to continue the seeded conversation" do
        agent = agent_class.new(
          session: Riffer::Agent::Session.new(
            messages: [
              Riffer::Messages::User.new("Hi"),
              Riffer::Messages::Assistant.new("Hello!"),
            ],
          ),
        )
        agent.generate("How are you?")
        user_messages = agent.session.messages.grep(Riffer::Messages::User)

        expect(user_messages.length).must_equal 2
        expect(user_messages.last.content).must_equal "How are you?"
      end

      it "uses init context for tool execution" do
        context_tool = stub_tool("ResumeContextTool") do
          description "Gets user info"
          params do
            required :field, :string
          end
          def call(context:, field:)
            text(context[field.to_sym] || "unknown")
          end
        end

        tc = context_tool
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          uses_tools [tc]
        end

        session = Riffer::Agent::Session.new(messages: [Riffer::Messages::User.new("Get my name")])
        agent = custom_agent_class.new(session: session, context: { user_name: "Alice" })
        provider = agent.provider
        provider.stub_response(
          "",
          tool_calls: [
            { name: "resume_context_tool", arguments: '{"field":"user_name"}' },
          ],
        )
        provider.stub_response("Your name is Alice!")

        agent.generate

        tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

        expect(tool_messages.first.content).must_equal "Alice"
      end

      it "does not prepend the agent's configured instructions" do
        messages = [
          Riffer::Messages::System.new("Custom instructions."),
          Riffer::Messages::User.new("Hello"),
        ]
        agent = agent_class.new(session: Riffer::Agent::Session.new(messages: messages))
        agent.generate
        system_messages = agent.session.messages.grep(Riffer::Messages::System)

        expect(system_messages.length).must_equal 1
        expect(system_messages.first.content).must_equal "Custom instructions."
      end

      it "executes pending tool calls left by a prior interrupt" do
        tc = stub_tool("CrossProcessPendingTool") do
          description "Simple tool"
          def call(context:)
            text("done")
          end
        end

        tool = tc
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          uses_tools [tool]
        end

        messages = [
          Riffer::Messages::User.new("Call tool"),
          Riffer::Messages::Assistant.new(
            "",
            tool_calls: [
              Riffer::Messages::Assistant::ToolCall.new(
                call_id: "c_1",
                name: "cross_process_pending_tool",
                arguments: "{}",
              ),
            ],
          ),
        ]
        agent = custom_agent_class.new(session: Riffer::Agent::Session.new(messages: messages))
        provider = agent.provider
        provider.stub_response("All done!")

        result = agent.generate

        expect(result.outcome.reason).must_equal :completed

        tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

        expect(tool_messages.length).must_equal 1
        expect(tool_messages.first.content).must_equal "done"
      end

      it "defaults context to a Riffer::Agent::Context with nil skills when not provided" do
        agent = agent_class.new(session: Riffer::Agent::Session.new(messages: [Riffer::Messages::User.new("Hello")]))

        expect(agent.context).must_be_instance_of Riffer::Agent::Context
        expect(agent.context.skills).must_be_nil
      end
    end

    describe "per-run step budget" do
      let(:tool_class) do
        stub_tool("ResumeStepTool") do
          description "Simple tool"
          def call(context:)
            text("done")
          end
        end
      end

      it "gives a new user message the full budget despite many prior assistant messages" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          max_steps 3
          uses_tools [tc]
        end

        history = (1..5).flat_map do |turn|
          [Riffer::Messages::User.new("Question #{turn}"), Riffer::Messages::Assistant.new("Answer #{turn}")]
        end
        agent = custom_agent_class.new(session: Riffer::Agent::Session.new(messages: history))
        provider = agent.provider
        2.times { provider.stub_response("", tool_calls: [{ name: "resume_step_tool", arguments: "{}" }]) }
        provider.stub_response("Final answer")

        result = agent.generate("Question 6")

        expect([result.outcome.reason, provider.calls.length]).must_equal [:completed, 3]
      end

      it "gives generate('Continue') a fresh budget after a :max_steps interrupt" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          max_steps 2
          uses_tools [tc]
        end

        agent = custom_agent_class.new
        provider = agent.provider
        2.times { provider.stub_response("", tool_calls: [{ name: "resume_step_tool", arguments: "{}" }]) }

        expect(agent.generate("Do stuff").outcome.reason).must_equal :max_steps

        provider.stub_response("", tool_calls: [{ name: "resume_step_tool", arguments: "{}" }])
        provider.stub_response("Final answer")

        result = agent.generate("Continue")

        expect([result.outcome.reason, provider.calls.length]).must_equal [:completed, 4]
      end

      it "counts a resume without a new user message against the same budget" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          max_steps 3
          uses_tools [tc]
        end

        agent = custom_agent_class.new
        provider = agent.provider
        4.times { provider.stub_response("", tool_calls: [{ name: "resume_step_tool", arguments: "{}" }]) }

        interrupted_once = false
        agent.session.on_message do |msg|
          if msg.is_a?(Riffer::Messages::Tool) && !interrupted_once
            interrupted_once = true
            throw :riffer_interrupt
          end
        end

        expect(agent.generate("Do stuff").outcome.reason).must_equal :interrupted

        result = agent.generate

        expect([result.outcome.reason, provider.calls.length]).must_equal [:max_steps, 3]
      end

      it "counts a cross-process resume without a new user message against the same budget" do
        tc = tool_class
        custom_agent_class = stub_agent("CustomAgent") do
          model "mock/riffer-1"
          max_steps 4
          uses_tools [tc]
        end

        seeded = Riffer::Agent::Session.new(
          messages: [
            Riffer::Messages::User.new("Original prompt"),
            Riffer::Messages::Assistant.new("Step 1", tool_calls: []),
            Riffer::Messages::Assistant.new("Step 2", tool_calls: []),
            Riffer::Messages::Assistant.new("Step 3", tool_calls: []),
          ],
        )
        agent = custom_agent_class.new(session: seeded)
        provider = agent.provider
        2.times { provider.stub_response("", tool_calls: [{ name: "resume_step_tool", arguments: "{}" }]) }

        result = agent.generate

        expect([result.outcome.reason, provider.calls.length]).must_equal [:max_steps, 1]
      end
    end

    describe "with structured_output" do
      it "returns parsed structured_output on in-memory resume" do
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
          structured_output do
            required :sentiment, :string
          end
        end

        agent = klass.new
        provider = agent.provider
        provider.stub_response('{"sentiment":"positive"}')

        interrupted_once = false
        agent.session.on_message do |_msg|
          unless interrupted_once
            interrupted_once = true
            throw :riffer_interrupt
          end
        end

        agent.generate("Analyze sentiment")

        provider.stub_response('{"sentiment":"negative"}')
        result = agent.generate("Continue")

        expect(result.structured_output).must_equal({ sentiment: "negative" })
      end

      it "returns parsed structured_output on cross-process resume" do
        klass = stub_agent("Agent") do
          model "mock/riffer-1"
          structured_output do
            required :sentiment, :string
          end
        end

        session = Riffer::Agent::Session.new(messages: [Riffer::Messages::User.new("Analyze sentiment")])
        agent = klass.new(session: session)
        provider = agent.provider
        provider.stub_response('{"sentiment":"positive"}')

        result = agent.generate

        expect(result.structured_output).must_equal({ sentiment: "positive" })
      end
    end
  end

  describe "resume via stream" do
    it "re-enters loop without prior interruption" do
      agent = agent_class.new
      agent.generate("Hello")
      events = agent.stream("Continue").to_a
      text_events = events.grep(Riffer::StreamEvents::TextDelta)

      expect(text_events).wont_be_empty
    end

    it "returns an Enumerator" do
      agent = agent_class.new
      interrupted_once = false
      agent.session.on_message do |_msg|
        unless interrupted_once
          interrupted_once = true
          throw :riffer_interrupt
        end
      end
      agent.generate("Hello")
      result = agent.stream("Continue")

      expect(result).must_be_instance_of Enumerator
    end

    it "yields stream events on in-memory resume" do
      agent = agent_class.new
      interrupted_once = false
      agent.session.on_message do |_msg|
        unless interrupted_once
          interrupted_once = true
          throw :riffer_interrupt
        end
      end
      agent.generate("Hello")
      events = agent.stream("Continue").to_a
      text_events = events.grep(Riffer::StreamEvents::TextDelta)

      expect(text_events).wont_be_empty
    end

    it "does not yield Interrupt event on successful resume" do
      agent = agent_class.new
      interrupted_once = false
      agent.session.on_message do |_msg|
        unless interrupted_once
          interrupted_once = true
          throw :riffer_interrupt
        end
      end
      agent.generate("Hello")
      events = agent.stream("Continue").to_a
      interrupt_event = events.find { |e| e.is_a?(Riffer::StreamEvents::Interrupt) }

      expect(interrupt_event).must_be_nil
    end

    describe "with a seeded session" do
      it "resumes from a session constructed with persisted messages" do
        session = Riffer::Agent::Session.new(
          messages: [
            Riffer::Messages::System.new("You are a helpful assistant."),
            Riffer::Messages::User.new("Hello"),
          ],
        )
        agent = agent_class.new(session: session)
        events = agent.stream.to_a
        text_events = events.grep(Riffer::StreamEvents::TextDelta)

        expect(text_events).wont_be_empty
      end

      it "runs the stream loop without a prompt when the session already has the last user message" do
        session = Riffer::Agent::Session.new(messages: [Riffer::Messages::User.new("Hello")])
        agent = agent_class.new(session: session)
        events = agent.stream.to_a
        interrupt_event = events.find { |e| e.is_a?(Riffer::StreamEvents::Interrupt) }

        expect(interrupt_event).must_be_nil
      end
    end
  end

  describe "multi-turn string continuation" do
    it "continues conversation when calling generate with a string on an agent with existing messages" do
      agent = agent_class.new
      agent.generate("Hello")
      messages_before = agent.session.messages.length

      result = agent.generate("Follow up")

      expect(result).must_be_instance_of Riffer::Agent::Response
      expect(agent.session.messages.length).must_be :>, messages_before
    end

    it "does not duplicate system messages on continuation" do
      agent = agent_class.new
      agent.generate("Hello")
      agent.generate("Follow up")
      system_messages = agent.session.messages.grep(Riffer::Messages::System)

      expect(system_messages.length).must_equal 1
    end

    it "appends new user message to existing history" do
      agent = agent_class.new
      agent.generate("Hello")
      agent.generate("Follow up")
      user_messages = agent.session.messages.grep(Riffer::Messages::User)

      expect(user_messages.length).must_equal 2
      expect(user_messages.last.content).must_equal "Follow up"
    end

    it "resumes after interrupt with a new user message" do
      agent = agent_class.new
      interrupted_once = false
      agent.session.on_message do |_msg|
        unless interrupted_once
          interrupted_once = true
          throw :riffer_interrupt
        end
      end

      result = agent.generate("Hello")

      expect(result.outcome.reason).must_equal :interrupted

      result = agent.generate("Continue please")

      expect(result.outcome.reason).must_equal :completed
      user_messages = agent.session.messages.grep(Riffer::Messages::User)

      expect(user_messages.length).must_equal 2
    end

    it "executes pending tool calls on string continuation" do
      tc = stub_tool("ContinuationPendingTool") do
        description "Simple tool"
        def call(context:)
          text("done")
        end
      end

      tool = tc
      custom_agent_class = stub_agent("CustomAgent") do
        model "mock/riffer-1"
        uses_tools [tool]
      end

      agent = custom_agent_class.new
      provider = agent.provider
      provider.stub_response(
        "",
        tool_calls: [
          { name: "continuation_pending_tool", arguments: "{}" },
          { name: "continuation_pending_tool", arguments: "{}" },
        ],
      )
      provider.stub_response("Done!")

      interrupted_once = false
      agent.session.on_message do |msg|
        if msg.is_a?(Riffer::Messages::Assistant) && !interrupted_once
          interrupted_once = true
          throw :riffer_interrupt
        end
      end

      result = agent.generate("Call tools")

      expect(result.outcome.reason).must_equal :interrupted
      tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

      expect(tool_messages.length).must_equal 0

      result = agent.generate("Go ahead")

      expect(result.outcome.reason).must_equal :completed
      tool_messages = agent.session.messages.grep(Riffer::Messages::Tool)

      expect(tool_messages.length).must_equal 2
    end

    it "places resumed tool results before the new user message" do
      tc = stub_tool("ContinuationOrderTool") do
        description "Simple tool"
        def call(context:)
          text("done")
        end
      end

      tool = tc
      custom_agent_class = stub_agent("CustomAgent") do
        model "mock/riffer-1"
        uses_tools [tool]
      end

      agent = custom_agent_class.new
      agent.provider.stub_response("", tool_calls: [{ name: "continuation_order_tool", arguments: "{}" }])
      agent.provider.stub_response("Done!")
      agent.session.on_message do |msg|
        agent.interrupt! if msg.is_a?(Riffer::Messages::Assistant) && msg.has_tool_calls?
      end

      expect(agent.generate("Call tool").outcome.reason).must_equal :interrupted

      agent.generate("Go ahead")
      roles = agent.session.messages.map(&:class)

      expect(roles.last(4)).must_equal [
        Riffer::Messages::Assistant,
        Riffer::Messages::Tool,
        Riffer::Messages::User,
        Riffer::Messages::Assistant,
      ]
    end

    it "resets the max_steps budget for each continuation" do
      tc = stub_tool("ContinuationStepTool") do
        description "Simple tool"
        def call(context:)
          text("done")
        end
      end

      tool = tc
      custom_agent_class = stub_agent("CustomAgent") do
        model "mock/riffer-1"
        max_steps 3
        uses_tools [tool]
      end

      agent = custom_agent_class.new
      provider = agent.provider
      3.times { provider.stub_response("", tool_calls: [{ name: "continuation_step_tool", arguments: "{}" }]) }
      provider.stub_response("Final answer")

      interrupted_once = false
      agent.session.on_message do |msg|
        if msg.is_a?(Riffer::Messages::Tool) && !interrupted_once
          interrupted_once = true
          throw :riffer_interrupt
        end
      end

      result = agent.generate("Do stuff")

      expect(result.outcome.reason).must_equal :interrupted

      result = agent.generate("Continue")

      expect([result.outcome.reason, provider.calls.length]).must_equal [:completed, 4]
    end

    it "continues conversation with stream" do
      agent = agent_class.new
      agent.generate("Hello")

      events = agent.stream("Follow up").to_a
      text_events = events.grep(Riffer::StreamEvents::TextDelta)

      expect(text_events).wont_be_empty

      user_messages = agent.session.messages.grep(Riffer::Messages::User)

      expect(user_messages.length).must_equal 2
    end
  end

  describe "interruptible callbacks with #stream" do
    it "yields Interrupt event" do
      agent = agent_class.new
      agent.session.on_message { |_msg| throw :riffer_interrupt }
      events = agent.stream("Hello").to_a
      interrupt_event = events.find { |e| e.is_a?(Riffer::StreamEvents::Interrupt) }

      expect(interrupt_event).wont_be_nil
    end

    it "yields Interrupt event with reason" do
      agent = agent_class.new
      agent.session.on_message { |_msg| throw :riffer_interrupt, "budget exceeded" }
      events = agent.stream("Hello").to_a
      interrupt_event = events.find { |e| e.is_a?(Riffer::StreamEvents::Interrupt) }

      expect(interrupt_event.reason).must_equal "budget exceeded"
    end

    it "yields Interrupt event with nil reason when none given" do
      agent = agent_class.new
      agent.session.on_message { |_msg| throw :riffer_interrupt }
      events = agent.stream("Hello").to_a
      interrupt_event = events.find { |e| e.is_a?(Riffer::StreamEvents::Interrupt) }

      expect(interrupt_event.reason).must_be_nil
    end
  end

  describe "message emit with #stream" do
    describe "on simple stream" do
      let(:emitted) { [] }
      let(:agent) do
        a = agent_class.new
        a.session.on_message { |msg| emitted << msg }
        a.stream("Hello").each { |_| }
        a
      end

      it "emits one message" do
        agent

        expect(emitted.length).must_equal 1
      end

      it "emits an assistant message" do
        agent

        expect(emitted.first).must_be_instance_of Riffer::Messages::Assistant
      end
    end

    describe "during tool calling loop" do
      let(:tool_class) do
        stub_tool("StreamEmitWeatherTool") do
          description "Gets the weather"
          params do
            required :city, :string
          end
          def call(context:, city:)
            text("Weather in #{city}: 20 degrees")
          end
        end
      end

      let(:emitted) { [] }
      let(:agent) do
        tc = tool_class
        agent_with_tools = stub_agent("AgentWithTools") do
          model "mock/riffer-1"
          uses_tools [tc]
        end

        a = agent_with_tools.new
        a.provider.stub_response(
          "",
          tool_calls: [
            { name: "stream_emit_weather_tool", arguments: '{"city":"Tokyo"}' },
          ],
        )
        a.provider.stub_response("The weather is nice!")

        a.session.on_message { |msg| emitted << msg }
        a.stream("What's the weather?").each { |_| }
        a
      end

      it "emits three messages" do
        agent

        expect(emitted.length).must_equal 3
      end

      it "emits assistant message first" do
        agent

        expect(emitted[0]).must_be_instance_of Riffer::Messages::Assistant
      end

      it "emits tool message second" do
        agent

        expect(emitted[1]).must_be_instance_of Riffer::Messages::Tool
      end

      it "emits final assistant message third" do
        agent

        expect(emitted[2]).must_be_instance_of Riffer::Messages::Assistant
      end
    end
  end

  describe "tracing" do
    before do
      skip "opentelemetry is not bundled" unless OTEL_SDK_AVAILABLE
      Riffer.config.tracing.enabled = true
      @exporter = install_in_memory_tracer_provider
    end

    after do
      Riffer.config.tracing.enabled = true
      Riffer.config.tracing.backend = nil
    end

    let(:agent_class) do
      stub_agent do
        identifier "traced-agent"
        model "mock/riffer-1"
      end
    end

    let(:tool_class) do
      stub_tool("RunTracingTool") do
        description "Traced tool"
        def call(context:)
          text("done")
        end
      end
    end

    let(:agent_class_with_tools) do
      tc = tool_class
      stub_agent do
        identifier "traced-agent"
        model "mock/riffer-1"
        uses_tools [tc]
      end
    end

    let(:agent_class_with_blocking_input) do
      klass = stub_agent do
        identifier "traced-agent"
        model "mock/riffer-1"
      end
      klass.guardrail(:before, with: RunTracingBlockingInputGuardrail)
      klass
    end

    let(:agent_class_with_blocking_output) do
      klass = stub_agent do
        identifier "traced-agent"
        model "mock/riffer-1"
      end
      klass.guardrail(:after, with: RunTracingBlockingOutputGuardrail)
      klass
    end

    let(:agent_class_with_passing_guardrail) do
      klass = stub_agent do
        identifier "traced-agent"
        model "mock/riffer-1"
      end
      klass.guardrail(:before, with: RunTracingPassingGuardrail)
      klass
    end

    let(:agent_class_with_transform_guardrail) do
      klass = stub_agent do
        identifier "traced-agent"
        model "mock/riffer-1"
      end
      klass.guardrail(:before, with: RunTracingTransformInputGuardrail)
      klass
    end

    let(:agent_class_with_raising_guardrail) do
      klass = stub_agent do
        identifier "traced-agent"
        model "mock/riffer-1"
      end
      klass.guardrail(:before, with: RunTracingRaisingGuardrail)
      klass
    end

    def run_span
      @exporter.finished_spans.find { |span| span.name.start_with?("invoke_agent") }
    end

    def guardrail_span
      @exporter.finished_spans.find { |span| span.name.start_with?("execute_guardrail") }
    end

    def generate_with_tool_loop(agent)
      agent.provider.stub_response(
        "",
        tool_calls: [{ name: "run_tracing_tool", arguments: "{}" }],
        token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50),
      )
      agent.provider.stub_response(
        "Done!",
        token_usage: Riffer::Providers::TokenUsage.new(
          input_tokens: 150,
          output_tokens: 75,
        ),
      )
      agent.generate("Call the tool")
    end

    def generate_with_raising_callback(agent)
      agent.session.on_message { raise "boom" }
      agent.generate("Hello")
    end

    it "names the span after the agent identifier" do
      agent_class.new.generate("Hello")

      expect(run_span.name).must_equal "invoke_agent traced-agent"
    end

    it "uses the restored identifier for the span name and gen_ai.agent.name" do
      Riffer::Agent.from_h(agent_class.new.to_h).generate("Hello")

      expect([run_span.name, run_span.attributes["gen_ai.agent.name"]]).must_equal(
        ["invoke_agent traced-agent", "traced-agent"],
      )
    end

    it "marks the span as internal" do
      agent_class.new.generate("Hello")

      expect(run_span.kind).must_equal :internal
    end

    it "sets the request attributes" do
      agent_class.new.generate("Hello")
      attributes = run_span.attributes.slice(
        "gen_ai.operation.name",
        "gen_ai.agent.name",
        "gen_ai.provider.name",
        "gen_ai.request.model",
      )

      expect(attributes).must_equal(
        {
          "gen_ai.operation.name" => "invoke_agent",
          "gen_ai.agent.name" => "traced-agent",
          "gen_ai.provider.name" => "mock",
          "gen_ai.request.model" => "riffer-1",
        },
      )
    end

    it "records the per-run step count across tool loops" do
      generate_with_tool_loop(agent_class_with_tools.new)

      expect(run_span.attributes["riffer.steps"]).must_equal 2
    end

    it "aggregates token usage across steps" do
      generate_with_tool_loop(agent_class_with_tools.new)
      usage = run_span.attributes.slice("gen_ai.usage.input_tokens", "gen_ai.usage.output_tokens")

      expect(usage).must_equal({ "gen_ai.usage.input_tokens" => 250, "gen_ai.usage.output_tokens" => 125 })
    end

    it "omits usage attributes when no call reports usage" do
      agent_class.new.generate("Hello")

      expect(run_span.attributes).wont_include "gen_ai.usage.input_tokens"
    end

    it "sums per-call cost onto the run span" do
      agent = agent_class_with_tools.new
      agent.provider.stub_response(
        "",
        tool_calls: [{ name: "run_tracing_tool", arguments: "{}" }],
        token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50, cost: 0.5),
      )
      agent.provider.stub_response(
        "Done!",
        token_usage: Riffer::Providers::TokenUsage.new(
          input_tokens: 150,
          output_tokens: 75,
          cost: 0.25,
        ),
      )
      agent.generate("Call the tool")

      expect(run_span.attributes["riffer.cost"]).must_equal 0.75
    end

    it "omits run cost when any call carries no cost" do
      agent = agent_class_with_tools.new
      agent.provider.stub_response(
        "",
        tool_calls: [{ name: "run_tracing_tool", arguments: "{}" }],
        token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50, cost: 0.5),
      )
      agent.provider.stub_response(
        "Done!",
        token_usage: Riffer::Providers::TokenUsage.new(
          input_tokens: 150,
          output_tokens: 75,
        ),
      )
      agent.generate("Call the tool")

      expect(run_span.attributes).wont_include "riffer.cost"
    end

    it "records cache token attributes when reported" do
      agent = agent_class.new
      agent.provider.stub_response(
        "Hello!",
        token_usage: Riffer::Providers::TokenUsage.new(
          input_tokens: 100,
          output_tokens: 50,
          cache_read_tokens: 30,
          cache_write_tokens: 10,
        ),
      )
      agent.generate("Hello")
      cache = run_span.attributes.slice(
        "gen_ai.usage.cache_read.input_tokens",
        "gen_ai.usage.cache_creation.input_tokens",
      )

      expect(cache).must_equal(
        { "gen_ai.usage.cache_read.input_tokens" => 30,
          "gen_ai.usage.cache_creation.input_tokens" => 10, },
      )
    end

    it "leaves the span status unset on success" do
      agent_class.new.generate("Hello")

      expect(run_span.status.code).must_equal OpenTelemetry::Trace::Status::UNSET
    end

    it "records the interrupt reason" do
      agent = agent_class.new
      agent.session.on_message { |msg| agent.interrupt!("approval needed") if msg.is_a?(Riffer::Messages::Assistant) }
      agent.generate("Hello")

      expect(run_span.attributes["riffer.interrupt.reason"]).must_equal "approval needed"
    end

    it "records the max steps interrupt reason" do
      tc = tool_class
      agent_with_max_steps = stub_agent do
        identifier "traced-agent"
        model "mock/riffer-1"
        uses_tools [tc]
        max_steps 1
      end
      generate_with_tool_loop(agent_with_max_steps.new)

      expect(run_span.attributes["riffer.interrupt.reason"]).must_equal "max_steps"
    end

    it "records the outcome reason on a completed run" do
      agent_class.new.generate("Hello")

      expect(run_span.attributes["riffer.outcome.reason"]).must_equal "completed"
    end

    it "omits the outcome detail when there is none" do
      agent_class.new.generate("Hello")

      expect(run_span.attributes).wont_include "riffer.outcome.detail"
    end

    it "records the outcome reason and detail on an interrupt" do
      agent = agent_class.new
      agent.session.on_message { |msg| agent.interrupt!("approval needed") if msg.is_a?(Riffer::Messages::Assistant) }
      agent.generate("Hello")

      expect(run_span.attributes.slice("riffer.outcome.reason", "riffer.outcome.detail")).must_equal(
        { "riffer.outcome.reason" => "interrupted", "riffer.outcome.detail" => "approval needed" },
      )
    end

    it "omits the interrupt reason on an interrupt without one" do
      agent = agent_class.new
      agent.session.on_message { |msg| agent.interrupt! if msg.is_a?(Riffer::Messages::Assistant) }
      agent.generate("Hello")

      expect(run_span.attributes).wont_include "riffer.interrupt.reason"
    end

    it "keeps the span status unset on interrupts" do
      agent = agent_class.new
      agent.session.on_message { |msg| agent.interrupt!("approval needed") if msg.is_a?(Riffer::Messages::Assistant) }
      agent.generate("Hello")

      expect(run_span.status.code).must_equal OpenTelemetry::Trace::Status::UNSET
    end

    it "records the tripwire guardrail" do
      agent_class_with_blocking_input.new.generate("Hello")

      expect(run_span.attributes["riffer.tripwire.guardrail"]).must_equal "run_tracing_blocking_input_guardrail"
    end

    it "records the tripwire reason" do
      agent_class_with_blocking_input.new.generate("Hello")

      expect(run_span.attributes["riffer.tripwire.reason"]).must_equal "Input blocked"
    end

    it "records the before phase" do
      agent_class_with_blocking_input.new.generate("Hello")

      expect(run_span.attributes["riffer.tripwire.phase"]).must_equal "before"
    end

    it "records the after phase" do
      agent_class_with_blocking_output.new.generate("Hello")

      expect(run_span.attributes["riffer.tripwire.phase"]).must_equal "after"
    end

    it "records zero steps when a before guardrail blocks" do
      agent_class_with_blocking_input.new.generate("Hello")

      expect(run_span.attributes["riffer.steps"]).must_equal 0
    end

    it "records usage from calls made before an after guardrail blocks" do
      agent = agent_class_with_blocking_output.new
      agent.provider.stub_response(
        "Hello!",
        token_usage: Riffer::Providers::TokenUsage.new(
          input_tokens: 100,
          output_tokens: 50,
        ),
      )
      agent.generate("Hello")

      expect(run_span.attributes["gen_ai.usage.input_tokens"]).must_equal 100
    end

    it "keeps the span status unset when a tripwire fires" do
      agent_class_with_blocking_input.new.generate("Hello")

      expect(run_span.status.code).must_equal OpenTelemetry::Trace::Status::UNSET
    end

    it "re-raises errors from the run" do
      expect { generate_with_raising_callback(agent_class.new) }.must_raise RuntimeError
    end

    it "marks the span status as error when the run raises" do
      begin
        generate_with_raising_callback(agent_class.new)
      rescue RuntimeError
        # swallow the raise — the recorded span is the subject under test
      end

      expect(run_span.status.code).must_equal OpenTelemetry::Trace::Status::ERROR
    end

    it "records the error type when the run raises" do
      begin
        generate_with_raising_callback(agent_class.new)
      rescue RuntimeError
        # swallow the raise — the recorded span is the subject under test
      end

      expect(run_span.attributes["error.type"]).must_equal "RuntimeError"
    end

    it "emits no span before the enumerator is consumed" do
      agent_class.new.stream("Hello")

      expect(@exporter.finished_spans).must_be_empty
    end

    it "emits the run span when the stream drains" do
      agent_class.new.stream("Hello").each { |_| }

      expect(run_span.name).must_equal "invoke_agent traced-agent"
    end

    it "parents the run span to the trace active at the stream call" do
      enumerator = nil
      Riffer::Tracing.in_span("host") { enumerator = agent_class.new.stream("Hello") }
      enumerator.each { |_| }
      host = @exporter.finished_spans.find { |span| span.name == "host" }

      expect(run_span.parent_span_id).must_equal host.span_id
    end

    it "aggregates streamed token usage" do
      agent = agent_class.new
      agent.provider.stub_response(
        "Hello!",
        token_usage: Riffer::Providers::TokenUsage.new(
          input_tokens: 100,
          output_tokens: 50,
        ),
      )
      agent.stream("Hello").each { |_| }
      usage = run_span.attributes.slice("gen_ai.usage.input_tokens", "gen_ai.usage.output_tokens")

      expect(usage).must_equal({ "gen_ai.usage.input_tokens" => 100, "gen_ai.usage.output_tokens" => 50 })
    end

    it "names the guardrail span after the guardrail" do
      agent_class_with_passing_guardrail.new.generate("Hello")

      expect(guardrail_span.name).must_equal "execute_guardrail run_tracing_passing_guardrail"
    end

    it "marks the guardrail span as internal" do
      agent_class_with_passing_guardrail.new.generate("Hello")

      expect(guardrail_span.kind).must_equal :internal
    end

    it "records the guardrail name attribute" do
      agent_class_with_passing_guardrail.new.generate("Hello")

      expect(guardrail_span.attributes["riffer.guardrail.name"]).must_equal "run_tracing_passing_guardrail"
    end

    it "records the guardrail phase" do
      agent_class_with_passing_guardrail.new.generate("Hello")

      expect(guardrail_span.attributes["riffer.guardrail.phase"]).must_equal "before"
    end

    it "records a pass action" do
      agent_class_with_passing_guardrail.new.generate("Hello")

      expect(guardrail_span.attributes["riffer.guardrail.action"]).must_equal "pass"
    end

    it "records a transform action" do
      agent_class_with_transform_guardrail.new.generate("Hello")

      expect(guardrail_span.attributes["riffer.guardrail.action"]).must_equal "transform"
    end

    it "records a block action" do
      agent_class_with_blocking_input.new.generate("Hello")

      expect(guardrail_span.attributes["riffer.guardrail.action"]).must_equal "block"
    end

    it "records the tripwire reason on a block" do
      agent_class_with_blocking_input.new.generate("Hello")

      expect(guardrail_span.attributes["riffer.tripwire.reason"]).must_equal "Input blocked"
    end

    it "omits the tripwire reason when not blocked" do
      agent_class_with_passing_guardrail.new.generate("Hello")

      expect(guardrail_span.attributes).wont_include "riffer.tripwire.reason"
    end

    it "leaves the guardrail span status unset on a block" do
      agent_class_with_blocking_input.new.generate("Hello")

      expect(guardrail_span.status.code).must_equal OpenTelemetry::Trace::Status::UNSET
    end

    it "records the after phase on an after guardrail span" do
      agent_class_with_blocking_output.new.generate("Hello")

      expect(guardrail_span.attributes["riffer.guardrail.phase"]).must_equal "after"
    end

    it "nests the guardrail span under the run span" do
      agent_class_with_passing_guardrail.new.generate("Hello")

      expect(guardrail_span.parent_span_id).must_equal run_span.span_id
    end

    it "records the error type when a guardrail raises" do
      begin
        agent_class_with_raising_guardrail.new.generate("Hello")
      rescue RuntimeError
        # swallow the raise — the recorded span is the subject under test
      end

      expect(guardrail_span.attributes["error.type"]).must_equal "RuntimeError"
    end

    it "marks the guardrail span status as error when a guardrail raises" do
      begin
        agent_class_with_raising_guardrail.new.generate("Hello")
      rescue RuntimeError
        # swallow the raise — the recorded span is the subject under test
      end

      expect(guardrail_span.status.code).must_equal OpenTelemetry::Trace::Status::ERROR
    end
  end

  describe "tags" do
    let(:agent_class) do
      stub_agent do
        identifier "tagged-agent"
        model "mock/riffer-1"
      end
    end

    let(:tool_class) do
      stub_tool("RunTagsTool") do
        description "Tagged tool"
        def call(context:)
          text("done")
        end
      end
    end

    let(:agent_class_with_tools) do
      tc = tool_class
      stub_agent do
        identifier "tagged-agent"
        model "mock/riffer-1"
        uses_tools [tc]
      end
    end

    describe "provider threading" do
      let(:defaults) { { "kind" => "agent", "agent" => "tagged-agent" } }

      it "passes normalized tags to the provider on generate" do
        agent = agent_class.new
        agent.generate("Hello", tags: { team: "growth", user_id: "u_1" })

        expect(agent.provider.calls.last[:tags]).must_equal defaults.merge("team" => "growth", "user_id" => "u_1")
      end

      it "stringifies symbol values and drops nil-valued entries" do
        agent = agent_class.new
        agent.generate("Hello", tags: { team: :growth, region: nil })

        expect(agent.provider.calls.last[:tags]).must_equal defaults.merge("team" => "growth")
      end

      it "passes tags on every provider call across the tool loop" do
        agent = agent_class_with_tools.new
        agent.provider.stub_response("", tool_calls: [{ name: "run_tags_tool", arguments: "{}" }])
        agent.provider.stub_response("Done!")
        agent.generate("Call the tool", tags: { team: "growth" })
        tags_per_call = agent.provider.calls.map { |c| c[:tags] }

        expect(tags_per_call).must_equal([defaults.merge("team" => "growth")] * 2)
      end

      it "passes tags to the provider on stream" do
        agent = agent_class.new
        agent.stream("Hello", tags: { team: "growth" }).each { |_| }

        expect(agent.provider.calls.last[:tags]).must_equal defaults.merge("team" => "growth")
      end

      it "passes only the default tags when none are given" do
        agent = agent_class.new
        agent.generate("Hello")

        expect(agent.provider.calls.last[:tags]).must_equal defaults
      end

      it "passes only the default tags for an empty hash" do
        agent = agent_class.new
        agent.generate("Hello", tags: {})

        expect(agent.provider.calls.last[:tags]).must_equal defaults
      end

      it "lets caller tags override the default tags" do
        agent = agent_class.new
        agent.generate("Hello", tags: { kind: "workflow", agent: "custom" })

        expect(agent.provider.calls.last[:tags]).must_equal({ "kind" => "workflow", "agent" => "custom" })
      end

      it "uses the restored identifier for an agent rebuilt from its wire hash" do
        agent = Riffer::Agent.from_h(agent_class.new.to_h)
        agent.generate("Hello")

        expect(agent.provider.calls.last[:tags]).must_equal defaults
      end
    end

    describe "tracing" do
      before do
        skip "opentelemetry is not bundled" unless OTEL_SDK_AVAILABLE
        Riffer.config.tracing.enabled = true
        @exporter = install_in_memory_tracer_provider
      end

      after do
        Riffer.config.tracing.enabled = true
        Riffer.config.tracing.backend = nil
      end

      def span_named(prefix)
        @exporter.finished_spans.find { |span| span.name.start_with?(prefix) }
      end

      it "stamps riffer.tag.* on the invoke_agent span" do
        agent_class.new.generate("Hello", tags: { team: "growth" })

        expect(span_named("invoke_agent").attributes["riffer.tag.team"]).must_equal "growth"
      end

      it "stamps riffer.tag.* on the chat span" do
        agent_class.new.generate("Hello", tags: { team: "growth" })

        expect(span_named("chat").attributes["riffer.tag.team"]).must_equal "growth"
      end

      it "stamps riffer.tag.* on the execute_tool span" do
        agent = agent_class_with_tools.new
        agent.provider.stub_response("", tool_calls: [{ name: "run_tags_tool", arguments: "{}" }])
        agent.provider.stub_response("Done!")
        agent.generate("Call the tool", tags: { team: "growth" })

        expect(span_named("execute_tool").attributes["riffer.tag.team"]).must_equal "growth"
      end

      it "stamps riffer.tag.* on chat spans emitted while streaming" do
        agent_class.new.stream("Hello", tags: { team: "growth" }).each { |_| }

        expect(span_named("chat").attributes["riffer.tag.team"]).must_equal "growth"
      end

      it "stamps riffer.tag.* on the execute_guardrail span" do
        klass = stub_agent do
          identifier "tagged-agent"
          model "mock/riffer-1"
        end
        klass.guardrail(:before, with: RunTracingPassingGuardrail)
        klass.new.generate("Hello", tags: { team: "growth" })

        expect(span_named("execute_guardrail").attributes["riffer.tag.team"]).must_equal "growth"
      end

      it "stamps only the default tags when no tags are given" do
        agent_class.new.generate("Hello")
        tag_attributes = span_named("invoke_agent").attributes.select { |key, _| key.start_with?("riffer.tag.") }

        expect(tag_attributes).must_equal({ "riffer.tag.kind" => "agent", "riffer.tag.agent" => "tagged-agent" })
      end
    end
  end
  describe "reasoning" do
    let(:part) { { type: :text, text: "Let me think", format: "mock-v1" } }

    it "attaches streamed reasoning parts to the accumulated assistant message" do
      agent = agent_class.new
      agent.provider.stub_response("Answer", reasoning: [part])
      agent.stream("Hi").each { |_| }
      assistant = agent.session.messages.last

      expect(assistant.reasoning.map(&:to_h)).must_equal [part]
      expect(assistant.reasoning_text).must_equal "Let me think"
    end

    it "yields ReasoningDelta and ReasoningDone before the text events" do
      agent = agent_class.new
      agent.provider.stub_response("Answer", reasoning: [part])
      events = agent.stream("Hi").to_a
      reasoning_done = events.find { |e| e.is_a?(Riffer::StreamEvents::ReasoningDone) }
      reasoning_index = events.index { |e| e.is_a?(Riffer::StreamEvents::ReasoningDelta) }
      text_index = events.index { |e| e.is_a?(Riffer::StreamEvents::TextDelta) }

      expect(reasoning_index).must_be :<, text_index
      expect(reasoning_done.part.to_h).must_equal part
    end

    it "persists a streamed part that has no format" do
      agent = agent_class.new
      agent.provider.define_singleton_method(:execute_stream) do |_params, yielder, request:|
        yielder << Riffer::StreamEvents::ReasoningDelta.new("Let me think")
        yield_reasoning_done(yielder, "Let me think")
        yielder << Riffer::StreamEvents::TextDone.new("Answer")
      end
      agent.stream("Hi").each { |_| }

      expect(agent.session.messages.last.reasoning.map(&:to_h)).must_equal [{ type: :text, text: "Let me think" }]
    end

    it "picks up the provider's reasoning parts when generating" do
      agent = agent_class.new
      agent.provider.stub_response("Answer", reasoning: [part])
      response = agent.generate("Hi")

      expect(agent.session.messages.last.reasoning.map(&:to_h)).must_equal [part]
      expect(response.reasoning.map(&:to_h)).must_equal [part]
    end

    it "leaves the response reasoning empty when the provider reports none" do
      agent = agent_class.new
      agent.provider.stub_response("Answer")

      expect(agent.generate("Hi").reasoning).must_equal []
    end
  end

  describe "deferred tools" do
    let(:list_events) do
      stub_tool("ListEvents") do
        description "Lists calendar events"
        def call(context:)
          text("3 events")
        end
      end
    end

    let(:create_event) do
      stub_tool("CreateEvent") do
        description "Creates a calendar event"
        def call(context:)
          text("created")
        end
      end
    end

    let(:get_weather) do
      stub_tool("GetWeather") do
        description "Gets the weather"
        def call(context:)
          text("sunny")
        end
      end
    end

    def connect_calendar(*tools)
      stub_tool("ConnectCalendar") do
        description "Connects the calendar"
        define_method(:call) { |context:| load_tools(tools) }
      end
    end

    def deferred_agent(uses:, deferred:, runtime: nil, **options)
      stub_agent("DeferredAgent") do
        model "mock/riffer-1"
        uses_tools uses
        deferred_tools deferred
        tool_runtime runtime if runtime
      end.new(**options)
    end

    def call(name, id)
      { name: name, arguments: "{}", call_id: id }
    end

    def tool_results(agent)
      agent.session.messages.grep(Riffer::Messages::Tool).map do |m|
        [m.tool_call_id, m.error_type, m.loaded_tools.map(&:name)]
      end
    end

    it "passes every deferred tool to the provider alongside the loaded-up-front tools" do
      loader = connect_calendar(list_events)
      agent = deferred_agent(uses: [loader], deferred: [list_events, create_event])
      agent.generate("hi")

      expect(agent.provider.calls.last.slice(:tools, :deferred_tools)).
        must_equal({ tools: [loader], deferred_tools: [list_events, create_event] })
    end

    it "passes the deferred tools to the provider when streaming" do
      agent = deferred_agent(uses: [get_weather], deferred: [list_events])
      agent.stream("hi").each { |_| }

      expect(agent.provider.calls.last[:deferred_tools]).must_equal [list_events]
    end

    it "passes no deferred_tools option when the agent defers nothing" do
      agent = agent_class.new
      agent.generate("hi")

      refute_includes agent.provider.calls.last.keys, :deferred_tools
    end

    it "lets the next turn call a tool that was loaded" do
      agent = deferred_agent(uses: [connect_calendar(list_events)], deferred: [list_events])
      agent.provider.stub_response("", tool_calls: [call("connect_calendar", "c_1")])
      agent.provider.stub_response("", tool_calls: [call("list_events", "c_2")])
      agent.provider.stub_response("Done")
      agent.generate("What's on today?")

      expect(tool_results(agent)).must_equal [["c_1", nil, ["list_events"]], ["c_2", nil, []]]
      expect(agent.session.messages.grep(Riffer::Messages::Tool).last.content).must_equal "3 events"
    end

    it "records a snapshot of each loaded tool's definition on the tool message that loaded it, and none otherwise" do
      agent = deferred_agent(uses: [connect_calendar(list_events)], deferred: [list_events])
      agent.provider.stub_response("", tool_calls: [call("connect_calendar", "c_1")])
      agent.provider.stub_response("", tool_calls: [call("list_events", "c_2")])
      agent.generate("What's on today?")

      expect(agent.session.messages.grep(Riffer::Messages::Tool).map(&:loaded_tools)).
        must_equal [[Riffer::Messages::Tool::LoadedTool.from_tool(list_events)], []]
    end

    it "refuses a call to an unloaded tool, keeping results in call order" do
      agent = deferred_agent(uses: [get_weather], deferred: [list_events, create_event])
      agent.provider.stub_response(
        "",
        tool_calls: [call("list_events", "c_1"), call("get_weather", "c_2"), call("create_event", "c_3")],
      )
      agent.generate("hi")

      expect(tool_results(agent)).must_equal [
        ["c_1", :tool_not_loaded, []], ["c_2", nil, []], ["c_3", :tool_not_loaded, []],
      ]
      expect(agent.session.messages.grep(Riffer::Messages::Tool).first.error).
        must_equal "Tool 'list_events' has not been loaded"
    end

    it "passes no unloaded tool to the runtime in tools:" do
      runtime = Class.new(Riffer::Tools::Runtime::Inline) do
        attr_reader :tool_names

        private

        def dispatch_tool_call(tool_call, tools:, context:, assistant_message: nil)
          @tool_names = tools.map(&:name)
          super
        end
      end.new
      agent = deferred_agent(uses: [get_weather], deferred: [list_events], runtime: runtime)
      agent.provider.stub_response("", tool_calls: [call("list_events", "c_1")])
      agent.generate("hi")

      expect(runtime.tool_names).must_equal ["get_weather"]
      expect(tool_results(agent)).must_equal [["c_1", :tool_not_loaded, []]]
    end

    it "refuses a call made in the same turn as the load of its tool" do
      agent = deferred_agent(uses: [connect_calendar(list_events)], deferred: [list_events])
      agent.provider.stub_response("", tool_calls: [call("connect_calendar", "c_1"), call("list_events", "c_2")])
      agent.provider.stub_response("", tool_calls: [call("list_events", "c_3")])
      agent.generate("hi")

      expect(tool_results(agent)).must_equal [
        ["c_1", nil, ["list_events"]], ["c_2", :tool_not_loaded, []], ["c_3", nil, []],
      ]
    end

    it "rejects a load of a tool that isn't deferred and loads nothing from it" do
      agent = deferred_agent(uses: [connect_calendar(list_events, get_weather), get_weather], deferred: [list_events])
      agent.provider.stub_response("", tool_calls: [call("connect_calendar", "c_1")])
      agent.provider.stub_response("", tool_calls: [call("list_events", "c_2")])
      agent.generate("hi")

      expect(tool_results(agent)).must_equal [["c_1", :invalid_tool_load, []], ["c_2", :tool_not_loaded, []]]
      expect(agent.session.messages.grep(Riffer::Messages::Tool).first.error).must_match(/get_weather/)
    end

    it "treats load_tools([]) as a successful load of nothing" do
      agent = deferred_agent(uses: [connect_calendar], deferred: [list_events])
      agent.provider.stub_response("", tool_calls: [call("connect_calendar", "c_1")])
      agent.provider.stub_response("", tool_calls: [call("list_events", "c_2")])
      agent.generate("hi")

      expect(tool_results(agent)).must_equal [["c_1", nil, []], ["c_2", :tool_not_loaded, []]]
    end

    it "accepts a re-load of a loaded tool, which stays loaded once" do
      agent = deferred_agent(uses: [connect_calendar(list_events)], deferred: [list_events])
      runtime = agent.tool_runtime
      tool_sets = []
      runtime.define_singleton_method(:execute) do |tool_calls, tools:, **options|
        tool_sets << tools.map(&:name)
        super(tool_calls, tools: tools, **options)
      end
      agent.provider.stub_response("", tool_calls: [call("connect_calendar", "c_1")])
      agent.provider.stub_response("", tool_calls: [call("connect_calendar", "c_2")])
      agent.provider.stub_response("", tool_calls: [call("list_events", "c_3")])
      agent.generate("hi")

      expect(tool_results(agent)).must_equal [
        ["c_1", nil, ["list_events"]], ["c_2", nil, ["list_events"]], ["c_3", nil, []],
      ]
      expect(tool_sets.last).must_equal %w[connect_calendar list_events]
    end

    it "works out the loaded set from a restored history" do
      loader = connect_calendar(list_events)
      original = deferred_agent(uses: [loader], deferred: [list_events])
      original.provider.stub_response("", tool_calls: [call("connect_calendar", "c_1")])
      original.generate("hi")
      persisted = JSON.parse(JSON.generate(original.session.messages.map(&:to_h)), symbolize_names: true)

      session = Riffer::Agent::Session.new(messages: persisted.map { |m| Riffer::Messages::Base.from_hash(m) })
      restored = original.class.new(session: session)
      restored.provider.stub_response("", tool_calls: [call("list_events", "c_2")])
      restored.generate("And now?")

      expect(tool_results(restored)).must_equal [["c_1", nil, ["list_events"]], ["c_2", nil, []]]
    end

    it "keeps the loaded set across agent to_h/from_h with body-less tool shells" do
      original = deferred_agent(uses: [connect_calendar(list_events)], deferred: [list_events])
      original.provider.stub_response("", tool_calls: [call("connect_calendar", "c_1")])
      original.generate("hi")

      # A body-less shell can't run, so a call to a tool in +tools:+ is answered without running it.
      runtime = Class.new(Riffer::Tools::Runtime::Inline) do
        private

        def dispatch_tool_call(tool_call, tools:, context:, assistant_message: nil)
          return super unless tools.any? { |tool| tool.name == tool_call.name }

          Riffer::Tools::Response.text("ran #{tool_call.name}")
        end
      end.new
      rebuilt = Riffer::Agent.from_h(
        original.to_h,
        session: Riffer::Agent::Session.new(messages: original.session.messages.dup),
        tool_runtime: runtime,
      )
      rebuilt.provider.stub_response("", tool_calls: [call("list_events", "c_2")])
      rebuilt.generate("And now?")

      expect(tool_results(rebuilt).last).must_equal ["c_2", nil, []]
    end

    it "matches a load against shells by name" do
      original = deferred_agent(uses: [connect_calendar], deferred: [list_events])
      runtime = Class.new(Riffer::Tools::Runtime::Inline) do
        define_method(:dispatch_tool_call) do |_tool_call, tools:, context:, assistant_message: nil|
          Riffer::Tools::Response.load_tools([ListEvents])
        end
        private :dispatch_tool_call
      end.new
      rebuilt = Riffer::Agent.from_h(original.to_h, tool_runtime: runtime)
      rebuilt.provider.stub_response("", tool_calls: [call("connect_calendar", "c_1")])
      rebuilt.generate("hi")

      expect(tool_results(rebuilt)).must_equal [["c_1", nil, ["list_events"]]]
    end

    it "refuses a pending call to an unloaded tool in a restored session" do
      list_events_call = Riffer::Messages::Assistant::ToolCall.new(call_id: "c_1", name: "list_events", arguments: "{}")
      pending = Riffer::Messages::Assistant.new("", tool_calls: [list_events_call])
      session = Riffer::Agent::Session.new(messages: [Riffer::Messages::User.new("hi"), pending])
      agent = deferred_agent(uses: [get_weather], deferred: [list_events], session: session)
      agent.generate

      expect(tool_results(agent)).must_equal [["c_1", :tool_not_loaded, []]]
    end

    it "refuses a same-turn call resumed after an interrupt that follows the load" do
      agent = deferred_agent(uses: [connect_calendar(list_events)], deferred: [list_events])
      agent.provider.stub_response("", tool_calls: [call("connect_calendar", "c_1"), call("list_events", "c_2")])
      agent.provider.stub_response("Done")
      interrupted = false
      agent.session.on_message do |message|
        next if interrupted || !message.is_a?(Riffer::Messages::Tool)

        interrupted = true
        agent.interrupt!("approval needed")
      end
      agent.generate("hi")
      agent.generate

      expect(tool_results(agent)).must_equal [["c_1", nil, ["list_events"]], ["c_2", :tool_not_loaded, []]]
    end

    it "leaves a refusal pending until resume when a runtime hook interrupts the turn" do
      runtime = Class.new(Riffer::Tools::Runtime::Inline) do
        attr_accessor :approved

        def hooked
          @hooked ||= []
        end

        def around_tool_call(tool_call, context:, assistant_message: nil)
          hooked << tool_call.call_id
          throw :riffer_interrupt, "approval needed" unless approved
          yield
        end
      end.new
      agent = deferred_agent(uses: [get_weather], deferred: [list_events], runtime: runtime)
      agent.provider.stub_response("", tool_calls: [call("list_events", "c_1"), call("get_weather", "c_2")])
      agent.provider.stub_response("Done")

      expect(agent.generate("hi").outcome.reason).must_equal :interrupted
      expect(tool_results(agent)).must_be_empty
      expect(agent.session.pending_tool_calls.last.map(&:call_id)).must_equal %w[c_1 c_2]

      runtime.approved = true
      agent.generate

      expect(runtime.hooked).must_equal %w[c_1 c_1 c_2]
      expect(tool_results(agent)).must_equal [["c_1", :tool_not_loaded, []], ["c_2", nil, []]]
    end

    describe "with the gateway strategy" do
      def gateway_agent(uses:, deferred:, name: "GatewayAgent", **options)
        stub_agent(name) do
          model "mock/riffer-1"
          uses_tools uses
          deferred_tools deferred, strategy: :gateway
        end.new(**options)
      end

      def gateway_call(name, id)
        {
          name: Riffer::Providers::DeferredToolGateway::Tool.name,
          arguments: JSON.generate(name: name, arguments: "{}"),
          call_id: id,
        }
      end

      def stub_load_and_call(agent)
        agent.provider.stub_response("", tool_calls: [call("connect_calendar", "c_1")])
        agent.provider.stub_response("", tool_calls: [gateway_call("list_events", "c_2")])
        agent.provider.stub_response("Done")
      end

      %i[generate stream].each do |mode|
        it "loads a tool that the model then calls by its real name (#{mode})" do
          agent = gateway_agent(uses: [connect_calendar(list_events)], deferred: [list_events])
          seen = []
          agent.session.on_message { |message| seen << message }
          stub_load_and_call(agent)
          mode == :generate ? agent.generate("What's on today?") : agent.stream("What's on today?").each { |_| }

          expect(tool_results(agent)).must_equal [["c_1", nil, ["list_events"]], ["c_2", nil, []]]
          expect(seen.grep(Riffer::Messages::Assistant).flat_map(&:tool_calls).map(&:name)).
            must_equal %w[connect_calendar list_events]
          expect(seen.grep(Riffer::Messages::Tool).map(&:name)).must_equal %w[connect_calendar list_events]
          expect(agent.session.messages.last.content).must_equal "Done"
        end
      end

      it "sends the same tools on every request and keeps the session's content unwrapped" do
        loader = connect_calendar(list_events)
        agent = gateway_agent(uses: [loader], deferred: [list_events])
        stub_load_and_call(agent)
        agent.generate("What's on today?")
        sent = agent.provider.calls.map { |c| c[:messages] }

        expect(agent.provider.calls.map { |c| c[:tools] }.uniq).
          must_equal [[loader, Riffer::Providers::DeferredToolGateway::Tool]]
        expect(sent.last.take(sent[1].size)).must_equal sent[1]
        expect(sent.last[2][:content]).must_match(/"name":"list_events"/)
        expect(agent.session.messages.grep(Riffer::Messages::Tool).first.content).must_equal ""
        expect(agent.provider.calls.none? { |c| c.key?(:deferred_tools) }).must_equal true
      end

      it "sends a load's description as it was at load time to an agent restored from JSON after a definition change" do
        loader = connect_calendar(list_events)
        original = gateway_agent(uses: [loader], deferred: [list_events])
        original.provider.stub_response("", tool_calls: [call("connect_calendar", "c_1")])
        original.provider.stub_response("Done")
        original.generate("What's on today?")
        load_text = original.provider.calls.last[:messages][2][:content]
        persisted = JSON.parse(JSON.generate(original.session.messages.map(&:to_h)), symbolize_names: true)
        list_events.description "Lists calendar events, newest first"

        session = Riffer::Agent::Session.new(messages: persisted.map { |m| Riffer::Messages::Base.from_hash(m) })
        restored = original.class.new(session: session)
        restored.generate("And now?")

        expect(restored.provider.calls.last[:messages][2][:content]).must_equal load_text
        expect(load_text).must_include '"description":"Lists calendar events"'
      end

      { "defers nothing" => false, "defers another tool" => true }.each do |label, defers_another|
        it "replays the history, and a new call is unknown, once the loaded tool isn't deferred (#{label})" do
          loader = connect_calendar(list_events)
          original = gateway_agent(uses: [loader], deferred: [list_events])
          stub_load_and_call(original)
          original.generate("What's on today?")
          before = original.provider.calls.last
          session = Riffer::Agent::Session.new(messages: original.session.messages)
          deferred = defers_another ? [create_event] : []

          restored = gateway_agent(uses: [loader], deferred: deferred, name: "RedeployedAgent", session: session)
          restored.provider.stub_response("", tool_calls: [gateway_call("list_events", "c_3")])
          restored.provider.stub_response("Done")
          restored.generate("And tomorrow?")
          sent = restored.provider.calls.first

          expect(sent[:tools]).must_equal before[:tools]
          expect(sent[:messages].take(before[:messages].size)).must_equal before[:messages]
          expect(tool_results(restored).last).must_equal ["c_3", :unknown_tool, []]
        end
      end

      it "refuses a gateway call to a tool that hasn't been loaded" do
        agent = gateway_agent(uses: [get_weather], deferred: [list_events])
        agent.provider.stub_response("", tool_calls: [gateway_call("list_events", "c_1")])
        agent.generate("hi")

        expect(tool_results(agent)).must_equal [["c_1", :tool_not_loaded, []]]
      end

      it "returns an error result for a gateway call it can't unwrap" do
        agent = gateway_agent(uses: [get_weather], deferred: [list_events])
        malformed = { name: Riffer::Providers::DeferredToolGateway::Tool.name, arguments: "{}", call_id: "c_1" }
        agent.provider.stub_response("", tool_calls: [malformed])
        agent.generate("hi")

        expect(tool_results(agent)).must_equal [["c_1", :unknown_tool, []]]
      end
    end
  end
end
