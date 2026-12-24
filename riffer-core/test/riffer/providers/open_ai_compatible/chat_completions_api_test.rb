# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::OpenAICompatible::ChatCompletionsAPI do
  let(:provider_class) do
    Class.new(Riffer::Providers::OpenAICompatible::ChatCompletionsAPI) do
      private

      def build_client
        Riffer::Providers::OpenAI::Client.new(api_key: "secret", base_url: "https://llm.example.test/v1")
      end
    end
  end
  let(:provider) { provider_class.new }
  let(:messages) { [Riffer::Messages::User.new("Hi")] }

  def request(options)
    provider.send(:build_request_params, provider_request(messages, "vendor-model", options))
  end

  it "generates through the subclass's client" do
    response = {
      id: "chatcmpl_1",
      object: "chat.completion",
      created: 0,
      model: "vendor-model-1",
      choices: [
        {
          index: 0,
          finish_reason: "stop",
          message: { role: "assistant", content: "Hello" },
        },
      ],
    }
    stub = stub_request(:post, "https://llm.example.test/v1/chat/completions").
      with(body: '{"model":"vendor-model","messages":[{"role":"user","content":"Hi"}]}').
      to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: response.to_json)

    result = provider.generate_text(prompt: "Hi", model: "vendor-model")

    assert_requested stub
    expect([result.content, result.finish_reason, result.model, result.reasoning]).
      must_equal ["Hello", :stop, "vendor-model-1", []]
  end

  it "streams through the subclass's client, opting into usage" do
    chunks = [
      { model: "vendor-model-1", choices: [{ index: 0, delta: { content: "Hello" } }] },
      { model: "vendor-model-1", choices: [{ index: 0, delta: {}, finish_reason: "stop" }] },
    ]
    stub = stub_request(:post, "https://llm.example.test/v1/chat/completions").
      with(body: '{"model":"vendor-model","messages":[{"role":"user","content":"Hi"}],' \
                 '"stream_options":{"include_usage":true},"stream":true}').
      to_return(status: 200, body: [*chunks.map { |chunk| "data: #{chunk.to_json}\n\n" }, "data: [DONE]\n\n"].join)

    stream_events = provider.stream_text(prompt: "Hi", model: "vendor-model").to_a

    assert_requested stub
    expect(stream_events.grep(Riffer::StreamEvents::TextDone).map(&:content)).must_equal ["Hello"]
    expect(stream_events.grep(Riffer::StreamEvents::FinishReasonDone).map(&:raw_finish_reason)).must_equal ["stop"]
  end

  describe "when the stream has no [DONE] sentinel" do
    def stream_choice(choice)
      stub_request(:post, "https://llm.example.test/v1/chat/completions").
        to_return(status: 200, body: "data: #{{ choices: [choice] }.to_json}\n\n")
      provider.stream_text(prompt: "Hi", model: "vendor-model")
    end

    it "raises IncompleteStreamError after the text already streamed" do
      stream = stream_choice({ index: 0, delta: { content: "Hel" } })
      received = []

      expect { stream.each { |event| received << event } }.must_raise Riffer::IncompleteStreamError
      expect(received.map(&:class)).must_equal [Riffer::StreamEvents::TextDelta]
    end

    it "raises IncompleteStreamError instead of finishing a partial tool call" do
      tool_call = { index: 0, id: "call_1", function: { name: "get_weather", arguments: '{"ci' } }
      stream = stream_choice({ index: 0, delta: { tool_calls: [tool_call] } })
      received = []

      expect { stream.each { |event| received << event } }.must_raise Riffer::IncompleteStreamError
      expect(received.map(&:class)).must_equal [Riffer::StreamEvents::ToolCallDelta]
    end

    it "raises IncompleteStreamError when the finish_reason is an empty string" do
      stream = stream_choice({ index: 0, delta: { content: "Hel" }, finish_reason: "" })

      expect { stream.to_a }.must_raise Riffer::IncompleteStreamError
    end

    it "completes on a finish_reason" do
      stream = stream_choice({ index: 0, delta: { content: "Hello" }, finish_reason: "stop" })

      expect(stream.map(&:class)).must_equal [
        Riffer::StreamEvents::TextDelta,
        Riffer::StreamEvents::TextDone,
        Riffer::StreamEvents::FinishReasonDone,
      ]
    end
  end

  { "eos" => :stop, "sensitive" => :content_filter, "network_error" => :error,
    "model_context_window_exceeded" => :context_window, }.each do |raw, reason|
      it "reads a vendor's #{raw} finish_reason as #{reason}" do
        stub_request(:post, "https://llm.example.test/v1/chat/completions").
          to_return(status: 200, body: { choices: [{ finish_reason: raw, message: { content: "Hi" } }] }.to_json)

        expect(provider.generate_text(prompt: "Hi", model: "vendor-model").finish_reason).must_equal reason
      end
    end

  {
    { code: 429, message: "Slow down" } => "Chat Completions stream error (429): Slow down",
    { message: "Slow down" } => "Chat Completions stream error: Slow down",
    "Slow down" => "Chat Completions stream error: Slow down",
  }.each do |stream_error, message|
    it "raises the stream error #{stream_error.inspect}" do
      stub_request(:post, "https://llm.example.test/v1/chat/completions").
        to_return(status: 200, body: "data: #{{ error: stream_error }.to_json}\n\n")
      error = expect { provider.stream_text(prompt: "Hi", model: "vendor-model").to_a }.must_raise Riffer::APIError

      expect(error.message).must_equal message
    end
  end

  it "keeps a streamed tool call's id and name when later chunks send them empty" do
    deltas = [
      { index: 0, id: "call_1", function: { name: "get_weather", arguments: '{"city":' } },
      { index: 0, id: "", function: { name: "", arguments: '"Toronto"}' } },
    ]
    chunks = deltas.map { |tool_call| { choices: [{ index: 0, delta: { tool_calls: [tool_call] } }] } }
    chunks << { choices: [{ index: 0, delta: {}, finish_reason: "tool_calls" }] }
    stub_request(:post, "https://llm.example.test/v1/chat/completions").
      to_return(status: 200, body: chunks.map { |chunk| "data: #{chunk.to_json}\n\n" }.join)

    events = provider.stream_text(prompt: "Hi", model: "vendor-model").to_a
    deltas_seen = events.grep(Riffer::StreamEvents::ToolCallDelta).map { |event| [event.item_id, event.name] }
    done = events.grep(Riffer::StreamEvents::ToolCallDone).map { |event| [event.call_id, event.name, event.arguments] }

    expect(deltas_seen).must_equal [%w[call_1 get_weather], %w[call_1 get_weather]]
    expect(done).must_equal [["call_1", "get_weather", '{"city":"Toronto"}']]
  end

  it "sends tags only as metadata" do
    params = request(tags: { "team" => "growth", "user_id" => "u_1" })

    expect(params.except(:messages, :model)).must_equal({ metadata: { "team" => "growth", "user_id" => "u_1" } })
  end

  it "sends the reasoning option as the spec's reasoning_effort" do
    expect(request(reasoning: "low").except(:messages, :model)).must_equal({ reasoning_effort: "low" })
  end

  it "keeps an explicit reasoning_effort over the reasoning option" do
    params = request(reasoning: "low", reasoning_effort: "high")

    expect(params.except(:messages, :model)).must_equal({ reasoning_effort: "high" })
  end

  describe "plain-text reasoning" do
    let(:vendor) { Class.new(provider_class) { define_method(:reasoning_format) { "acme-v1" } }.new }

    def stub_completion(message)
      stub_request(:post, "https://llm.example.test/v1/chat/completions").to_return(
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: { choices: [{ index: 0, finish_reason: "stop", message: { role: "assistant", **message } }] }.to_json,
      )
    end

    def stub_stream(*deltas)
      chunks = deltas.map { |delta| "data: #{{ choices: [{ index: 0, delta: delta }] }.to_json}\n\n" }
      stub_request(:post, "https://llm.example.test/v1/chat/completions").
        to_return(status: 200, body: [*chunks, "data: [DONE]\n\n"].join)
    end

    def reasoning_part(text, format: nil)
      Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: text, format: format)
    end

    def convert(from, reasoning)
      assistant = Riffer::Messages::Assistant.new("Hello", reasoning: reasoning)
      from.send(:convert_messages_to_chat_completions_format, [assistant]).first
    end

    %i[reasoning_content reasoning].each do |field|
      it "captures #{field} from a response" do
        stub_completion(content: "Hello", field => "Think")

        result = vendor.generate_text(prompt: "Hi", model: "vendor-model")

        expect(result.reasoning).must_equal [reasoning_part("Think", format: "acme-v1:#{field}")]
        expect(result.content).must_equal "Hello"
      end

      it "captures #{field} from a stream" do
        stub_stream({ field => "Thi", content: nil }, { field => "nk" }, { content: "Hello", field => nil })

        events = vendor.stream_text(prompt: "Hi", model: "vendor-model").to_a

        expect(events.grep(Riffer::StreamEvents::ReasoningDelta).map(&:content)).must_equal %w[Thi nk]
        expect(events.grep(Riffer::StreamEvents::ReasoningDone).map(&:part)).
          must_equal [reasoning_part("Think", format: "acme-v1:#{field}")]
        expect(events.grep(Riffer::StreamEvents::TextDone).map(&:content)).must_equal ["Hello"]
      end

      it "replays #{field} unchanged under the same field" do
        reasoning = [reasoning_part(" Think\n", format: "acme-v1:#{field}")]

        expect(convert(vendor, reasoning)).must_equal({ role: "assistant", content: "Hello", field => " Think\n" })
      end
    end

    it "replays the reasoning of a tool-calling turn beside its tool calls" do
      call = { id: "call_1", type: "function", function: { name: "lookup", arguments: "{}" } }
      stub_completion(content: nil, reasoning_content: "Think", tool_calls: [call])

      turn = vendor.generate_text(prompt: "Hi", model: "vendor-model")

      expect(vendor.send(:convert_messages_to_chat_completions_format, [turn])).
        must_equal [{ role: "assistant", tool_calls: [call], reasoning_content: "Think" }]
    end

    it "captures text sent in both fields once" do
      stub_completion(content: "Hello", reasoning_content: "Think", reasoning: "Think")

      expect(vendor.generate_text(prompt: "Hi", model: "vendor-model").reasoning.map(&:text)).must_equal ["Think"]
    end

    it "captures no reasoning from an empty field" do
      stub_completion(content: "Hello", reasoning_content: "")

      expect(vendor.generate_text(prompt: "Hi", model: "vendor-model").reasoning).must_equal []
    end

    it "joins the reasoning of merged turns" do
      reasoning = %w[One Two].map { |text| reasoning_part(text, format: "acme-v1:reasoning") }

      expect(convert(vendor, reasoning)[:reasoning]).must_equal "One\n\nTwo"
    end

    it "never replays another vendor's reasoning" do
      reasoning = [reasoning_part("Think", format: "other-v1:reasoning"), reasoning_part("Think")]

      expect(convert(vendor, reasoning)).must_equal({ role: "assistant", content: "Hello" })
    end

    it "captures but never replays reasoning without a reasoning format" do
      stub_completion(content: "Hello", reasoning_content: "Think")

      turn = provider.generate_text(prompt: "Hi", model: "vendor-model")

      expect(turn.reasoning).must_equal [reasoning_part("Think")]
      expect(convert(provider, turn.reasoning)).must_equal({ role: "assistant", content: "Hello" })
    end
  end

  describe "unsupported options" do
    let(:unsupported_class) do
      Class.new(provider_class) do
        private

        def unsupported_options = %i[metadata stream_options structured_output reasoning tools seed web_search]
      end
    end
    let(:provider) { unsupported_class.new }
    let(:structured_output) { Riffer::Agent::StructuredOutput.new(Riffer::Params.new) }

    it "leaves tags and the usage opt-in out of a streamed request" do
      chunk = { choices: [{ index: 0, delta: { content: "Hello" }, finish_reason: "stop" }] }
      stub = stub_request(:post, "https://llm.example.test/v1/chat/completions").
        with(body: '{"model":"vendor-model","messages":[{"role":"user","content":"Hi"}],"stream":true}').
        to_return(status: 200, body: "data: #{chunk.to_json}\n\ndata: [DONE]\n\n")

      provider.stream_text(prompt: "Hi", model: "vendor-model", tools: [], tags: { "team" => "growth" }).to_a

      assert_requested stub
    end

    it "still sends the vendor's own field for the user_id tag" do
      unsupported_class.define_method(:user_id_params) { |user_id| { user: user_id } }

      expect(request(tags: { "user_id" => "u_1" }).except(:messages, :model)).must_equal({ user: "u_1" })
    end

    {
      metadata: { "team" => "growth" },
      stream_options: { include_usage: true },
      reasoning: "low",
      seed: 1,
      web_search: true,
    }.each do |name, value|
      it "raises when the caller asks for #{name}" do
        error = expect { request(name => value) }.must_raise Riffer::ArgumentError
        expect(error.message).must_match(/does not support #{name}\z/)
      end
    end

    it "raises when the caller passes tools" do
      tool = stub_tool("ListEvents") { description "Lists calendar events" }

      error = expect { request(tools: [tool]) }.must_raise Riffer::ArgumentError
      expect(error.message).must_match(/does not support tools\z/)
    end

    it "names every unsupported option in one error" do
      error = expect { request(seed: 1, web_search: true) }.must_raise Riffer::ArgumentError
      expect(error.message).must_match(/does not support seed, web_search\z/)
    end

    it "raises before the stream is read" do
      expect { provider.stream_text(prompt: "Hi", model: "vendor-model", seed: 1) }.must_raise Riffer::ArgumentError
    end

    it "raises for an agent's reasoning level" do
      error = expect do
        provider.generate_text(prompt: "Hi", model: "vendor-model", riffer_reasoning_level: :low)
      end.must_raise Riffer::ArgumentError
      expect(error.message).must_match(/does not support reasoning\z/)
    end

    it "raises for native structured output" do
      error = expect { request(structured_output: structured_output) }.must_raise Riffer::ArgumentError
      expect(error.message).must_match(/does not support structured_output\z/)
    end

    it "allows prompted structured output" do
      prompted = Riffer::Agent::StructuredOutput.new(Riffer::Params.new, strategy: :prompted)
      stub = stub_request(:post, "https://llm.example.test/v1/chat/completions").
        with { |sent| !JSON.parse(sent.body).key?("response_format") }.
        to_return(status: 200, body: '{"choices":[{"message":{"content":"{}"},"finish_reason":"stop"}]}')

      provider.generate_text(prompt: "Hi", model: "vendor-model", structured_output: prompted)

      assert_requested stub
    end
  end

  describe "file data with stream_request_bodies" do
    after { Riffer.config.stream_request_bodies = false }

    {
      "image/png" => ->(result) { result.dig(:image_url, :url) },
      "application/pdf" => ->(result) { result.dig(:file, :file_data) },
    }.each do |media_type, extract|
      it "joins the #{media_type} data URI when off" do
        file = Riffer::Messages::User::FilePart.new(data: "QUJD", media_type: media_type)
        result = extract.call(provider.send(:convert_file_part_to_chat_completions_format, file))

        expect(result).must_be_instance_of String
        expect(result).must_equal "data:#{media_type};base64,QUJD"
      end

      it "defers joining the #{media_type} data URI when on" do
        Riffer.config.stream_request_bodies = true
        file = Riffer::Messages::User::FilePart.new(data: "QUJD", media_type: media_type)
        result = extract.call(provider.send(:convert_file_part_to_chat_completions_format, file))

        expect(result).must_be_instance_of Riffer::HTTP::DataURI
        expect(result.to_json).must_equal "data:#{media_type};base64,QUJD".to_json
      end
    end
  end
end
