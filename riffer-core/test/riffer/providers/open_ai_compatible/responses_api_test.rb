# frozen_string_literal: true

require "test_helper"
require "openai"

describe Riffer::Providers::OpenAICompatible::ResponsesAPI do
  let(:provider_class) do
    Class.new(Riffer::Providers::OpenAICompatible::ResponsesAPI) do
      private

      def build_client
        OpenAI::Client.new(api_key: "secret", base_url: "https://llm.example.test/v1")
      end

      def reasoning_format = "vendor-v1"
    end
  end
  let(:provider) { provider_class.new }
  let(:messages) { [Riffer::Messages::User.new("Hi")] }

  def request(options)
    provider.send(:build_request_params, messages, "vendor-model", options)
  end

  it "generates through the subclass's client" do
    response = {
      id: "resp_1",
      object: "response",
      created_at: 0,
      model: "vendor-model-1",
      status: "completed",
      output: [
        {
          type: "message",
          id: "msg_1",
          role: "assistant",
          status: "completed",
          content: [{ type: "output_text", text: "Hello", annotations: [] }],
        },
      ],
    }
    stub = stub_request(:post, "https://llm.example.test/v1/responses").
      with(body: '{"input":[{"role":"user","content":"Hi"}],"model":"vendor-model"}').
      to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: response.to_json)

    result = provider.generate_text(prompt: "Hi", model: "vendor-model")

    assert_requested stub
    expect([result.content, result.finish_reason, result.model]).must_equal ["Hello", :stop, "vendor-model-1"]
  end

  it "sends tags only as metadata" do
    params = request(tags: { "team" => "growth", "user_id" => "u_1" })

    expect(params.except(:input, :model)).must_equal(metadata: { "team" => "growth", "user_id" => "u_1" })
  end

  it "sends the reasoning effort with an automatic summary" do
    expect(request(reasoning: "low")[:reasoning]).must_equal(effort: "low", summary: "auto")
  end

  it "rejects web search" do
    error = expect { request(web_search: true) }.must_raise Riffer::ArgumentError
    expect(error.message).must_match "does not support web search"
  end

  it "rejects deferred tools loaded natively" do
    tool = stub_tool("ListEvents") { description "Lists calendar events" }

    error = expect { request(deferred_tools: [tool]) }.must_raise Riffer::ArgumentError
    expect(error.message).must_match "does not load deferred tools natively"
  end

  it "tags captured reasoning with the subclass's format" do
    item = OpenAI::Models::Responses::ResponseReasoningItem.new(id: "rs_1", summary: [], encrypted_content: "enc")

    expect(provider.send(:build_reasoning_parts, item).map(&:format)).must_equal ["vendor-v1"]
  end

  it "requires a subclass to name its reasoning format" do
    bare = Class.new(Riffer::Providers::OpenAICompatible::ResponsesAPI).new

    expect { bare.send(:reasoning_format) }.must_raise NotImplementedError
  end
end
