# Mock Provider

The Mock provider is a mock provider for testing agents without making real API calls.

## Usage

No additional gems required. Pass an instance as the agent's [`provider`](../AGENTS.md#provider), so the agent keeps the model it uses in production:

```ruby
class SupportAgent < Riffer::Agent
  model 'openai/gpt-5-mini'
  instructions 'You are helpful.'
  uses_tools [MyTool]
end

provider = Riffer::Providers::Mock.new
agent = SupportAgent.new(provider: provider)
```

Or use the `mock` provider identifier, for an agent that only exists in tests:

```ruby
class TestableAgent < Riffer::Agent
  model 'mock/any'  # The model name doesn't matter for mock provider
end

agent = TestableAgent.new
provider = agent.provider
```

## Stubbing Responses

Use `stub_response` to queue responses:

```ruby
provider = Riffer::Providers::Mock.new
agent = SupportAgent.new(provider: provider)

# Stub a simple text response
provider.stub_response("Hello, I'm here to help!")

# Now generate will return the stubbed response
response = agent.generate("Hi")
response.content
# => "Hello, I'm here to help!"
```

## Stubbing Tool Calls

Stub responses that trigger tool execution:

```ruby
provider.stub_response("", tool_calls: [
  {name: "my_tool", arguments: '{"query":"test"}'}
])

# Queue the response after tool execution
provider.stub_response("Based on the tool result, here's my answer.")

response = agent.generate("Use the tool")
```

## Stubbing Reasoning

Stub [reasoning parts](../MESSAGES.md#reasoning) to exercise your application's persistence of them. Hashes are normalized into `Riffer::Messages::Assistant::ReasoningPart`s:

```ruby
provider.stub_response("42", reasoning: [
  {type: :text, text: "The user wants the answer.", format: "mock-v1"},
  {type: :encrypted, data: "b3BhcXVl", signature: "sig", format: "mock-v1"}
])

response = agent.generate("What is the answer?")
response.reasoning.map(&:type)  # => [:text, :encrypted]
agent.session.messages.last.reasoning_text  # => "The user wants the answer."
```

When streaming, each part is emitted as a `ReasoningDelta` (only when it carries `text`) followed by a `ReasoningDone` carrying the part, ahead of the text events.

An agent's [`reasoning`](../AGENTS.md#reasoning) level needs no catalog entry on the mock provider: it maps every level to no params, so `calls` show only your `model_options` unless a [catalog](../CATALOG.md) entry maps the level. The entry is the one under the agent's model string when you set the mock as its `provider`, and under `mock/...` otherwise.

## Stubbing the Response Model

Pass `model:` to stub the id the provider reports for the [model that answered](../MESSAGES.md#response-model). Without it, the message carries the requested model:

```ruby
provider.stub_response("Hi", model: "riffer-1-2026-03-17")

response = agent.generate("Hi")
response.model  # => "riffer-1-2026-03-17"
```

When streaming, it arrives on the `FinishReasonDone` event's `model`.

## Queueing Multiple Responses

Responses are consumed in order:

```ruby
provider.stub_response("First response")
provider.stub_response("Second response")
provider.stub_response("Third response")

agent.generate("Message 1").content  # => "First response"
agent.generate("Message 2").content  # => "Second response"
agent.generate("Message 3").content  # => "Third response"
agent.generate("Message 4").content  # => "Mock response" (default)
```

## Inspecting Calls

Access recorded calls for assertions:

```ruby
provider.calls
# => [
#   {messages: [...], model: "any", tools: [...], ...},
#   {messages: [...], model: "any", tools: [...], ...}
# ]

# Check what was sent
expect(provider.calls.last[:messages].last[:content]).to eq("Hi")
```

Each message is recorded as its `to_h`, so an assistant message has `parts` rather than `content` (see [Messages — Parts](../MESSAGES.md#parts)).

The Mock provider loads [deferred tools](../AGENTS.md#deferred_tools-experimental) natively, so you can test them without a real provider. For an agent with deferred tools, each recorded call also has `deferred_tools:`, every deferred tool whether loaded or not. With the [gateway strategy](../AGENTS.md#deferred-tools-strategy-experimental) it doesn't load them natively: recorded calls have no `deferred_tools:`, the gateway is last in `tools:`, the messages are as the gateway sends them, and a stubbed call to the gateway (`Riffer::Providers::DeferredToolGateway::Tool.name`) comes back as a call to the real tool.

## Clearing State

Reset stubbed responses:

```ruby
provider.clear_stubs
```

## Example Test

```ruby
require 'minitest/autorun'

class MyAgentTest < Minitest::Test
  def setup
    @provider = Riffer::Providers::Mock.new
    @agent = SupportAgent.new(provider: @provider)
  end

  def test_generates_response
    @provider.stub_response("Hello!")

    response = @agent.generate("Hi")

    assert_equal "Hello!", response.content
  end

  def test_executes_tool
    @provider.stub_response("", tool_calls: [
      {name: "weather_tool", arguments: '{"city":"Tokyo"}'}
    ])
    @provider.stub_response("The weather is sunny.")

    response = @agent.generate("What's the weather?")

    assert_equal "The weather is sunny.", response.content
    assert_equal 2, @provider.calls.length
  end

  def test_passes_context_to_tools
    @provider.stub_response("", tool_calls: [
      {name: "user_tool", arguments: '{}'}
    ])
    @provider.stub_response("Done.")

    agent = SupportAgent.new(context: {user_id: 123}, provider: @provider)
    agent.generate("Do something")

    # Tool receives the context
  end
end
```

## Streaming

The mock provider also supports streaming:

```ruby
provider.stub_response("Hello world.")

events = []
agent.stream("Hi").each { |e| events << e }

# Events include TextDelta and TextDone
text_deltas = events.select { |e| e.is_a?(Riffer::StreamEvents::TextDelta) }
text_done = events.find { |e| e.is_a?(Riffer::StreamEvents::TextDone) }
```

## Web Search

The mock provider emits web search events when `web_search: true` is set in the agent's `model_options`:

```ruby
class SearchingAgent < Riffer::Agent
  model 'mock/any'
  model_options web_search: true
end

agent = SearchingAgent.new
agent.provider.stub_response("Here are the latest results.")

events = []
agent.stream("What's new in Ruby?").each { |e| events << e }

# Events include WebSearchStatus and WebSearchDone before text events
search_statuses = events.select { |e| e.is_a?(Riffer::StreamEvents::WebSearchStatus) }
search_done = events.find { |e| e.is_a?(Riffer::StreamEvents::WebSearchDone) }
search_done.query    # => "mock search query"
search_done.sources  # => [{title: "Example", url: "https://example.com"}]
```

## Initial Responses

Pass responses during initialization:

```ruby
provider = Riffer::Providers::Mock.new(responses: [
  {content: "First"},
  {content: "Second"}
])
```

## Default Response

When no stubs are queued and initial responses are exhausted, the provider returns:

```ruby
{role: "assistant", content: "Mock response"}
```
