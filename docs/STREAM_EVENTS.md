# Stream Events

When streaming responses, Riffer emits typed events that represent incremental updates from the LLM.

## Using Streaming

Use `stream` instead of `generate` to receive events as they arrive:

```ruby
agent = MyAgent.new

agent.stream("Tell me a story").each do |event|
  case event
  when Riffer::StreamEvents::TextDelta
    print event.content
  when Riffer::StreamEvents::TextDone
    puts "\n[Complete]"
  when Riffer::StreamEvents::ToolCallDelta
    # Tool call being built
  when Riffer::StreamEvents::ToolCallDone
    puts "[Tool: #{event.name}]"
  when Riffer::StreamEvents::ToolExecutionDone
    puts "[Tool #{event.name} finished in #{event.duration.round(2)}s]"
  when Riffer::StreamEvents::WebSearchStatus
    puts "[Searching: #{event.status}]"
  when Riffer::StreamEvents::WebSearchDone
    puts "[Search complete: #{event.query}]"
  end
end
```

## Event Types

### TextDelta

Emitted when incremental text content is received:

```ruby
event = Riffer::StreamEvents::TextDelta.new("Hello ")
event.role     # => :assistant
event.content  # => "Hello "
event.to_h     # => {role: :assistant, content: "Hello "}
```

Use this to display text in real-time as it streams.

### TextDone

Emitted when text generation is complete:

```ruby
event = Riffer::StreamEvents::TextDone.new("Hello, how can I help you?")
event.role     # => :assistant
event.content  # => "Hello, how can I help you?"
event.to_h     # => {role: :assistant, content: "Hello, how can I help you?"}
```

Fires once per model response, after its last `TextDelta`, and contains the response's full text: every text block the provider returned, concatenated in order, so it always equals the joined `TextDelta` contents. A response that carries no text (for example, only tool calls) emits no `TextDone`.

The agent loop builds the message's [text parts](MESSAGES.md#parts) from the `TextDelta` events: the deltas between two other parts (reasoning, a tool call, a server tool block) form one text part. An adapter that sends no deltas gets one text part, from `TextDone`, at the end of the turn.

### ToolCallDelta

Emitted when tool call arguments are being streamed:

```ruby
event = Riffer::StreamEvents::ToolCallDelta.new(
  item_id: "item_123",
  name: "weather_tool",
  arguments_delta: '{"city":'
)
event.role             # => :assistant
event.item_id          # => "item_123"
event.name             # => "weather_tool"
event.arguments_delta  # => '{"city":'
```

The `name` may only be present in the first delta. Accumulate `arguments_delta` to build the complete arguments.

### ToolCallDone

Emitted when a tool call is complete:

```ruby
event = Riffer::StreamEvents::ToolCallDone.new(
  item_id: "item_123",
  call_id: "call_456",
  name: "weather_tool",
  arguments: '{"city":"Tokyo"}'
)
event.role       # => :assistant
event.item_id    # => "item_123"
event.call_id    # => "call_456"
event.name       # => "weather_tool"
event.arguments  # => '{"city":"Tokyo"}'
```

Contains the complete tool call information. The model has finished writing the call, but the tool has not run yet: `ToolExecutionStart` and `ToolExecutionDone` follow when it does.

### ToolExecutionStart

Emitted by the agent loop when a tool call starts running:

```ruby
event = Riffer::StreamEvents::ToolExecutionStart.new(
  call_id: "call_456",
  name: "weather_tool",
  arguments: '{"city":"Tokyo"}'
)
event.role       # => :tool
event.call_id    # => "call_456"
event.name       # => "weather_tool"
event.arguments  # => '{"city":"Tokyo"}'
event.to_h       # => {role: :tool, call_id: "call_456", name: "weather_tool", arguments: '{"city":"Tokyo"}'}
```

### ToolExecutionDone

Emitted by the agent loop when a tool call finishes running, with its result and how long it took:

```ruby
event = Riffer::StreamEvents::ToolExecutionDone.new(
  call_id: "call_456",
  name: "weather_tool",
  arguments: '{"city":"Tokyo"}',
  content: "Sunny, 22°C",
  error: nil,
  error_type: nil,
  duration: 0.84
)
event.role         # => :tool
event.call_id      # => "call_456"
event.content      # => "Sunny, 22°C" (what the tool returned)
event.error        # => nil (the error message when the call failed)
event.error_type   # => nil (the error type when the call failed, e.g. :timeout_error)
event.duration     # => 0.84 (seconds)
event.token_usage  # => nil (or the usage the tool reported)
```

Every call gets one `ToolExecutionStart` and one `ToolExecutionDone`, matched by `call_id`, including calls riffer refuses itself: an unknown tool comes back with `error_type: :unknown_tool` and a deferred tool that hasn't been loaded with `:tool_not_loaded` (see [Tools — Error Handling](TOOL_ADVANCED.md#error-handling)). `duration` measures the call in the [tool runtime](TOOL_ADVANCED.md#tool-runtime), including any `around_tool_call` hook. `token_usage` is a `Riffer::Providers::TokenUsage` when the tool [reported its own usage](TOOLS.md#reporting-token-usage).

With the `Threaded` or `Fibers` runtime the calls in a batch run concurrently, so their events interleave and each `ToolExecutionDone` arrives when that call finishes: a fast call's done event comes before a slow call's, whatever order the model made them in. With `Inline`, each call's pair arrives before the next call starts.

The done event reports what the tool returned, before the agent checks it. A tool that loads a tool which isn't one of the agent's deferred tools reports success here, but the agent sends the model an `:invalid_tool_load` error instead (see [Tools — Loading Deferred Tools](TOOLS.md#loading-deferred-tools-experimental)); read the result the model saw from the `Riffer::Messages::Tool` in the session.

If you stop reading the stream partway through a batch, none of that batch's results are added to the session: they look pending, so resuming the agent runs those calls again. See [Concurrent Runtimes and Streaming](TOOL_ADVANCED.md#concurrent-runtimes-and-streaming) for when the rest of the batch runs.

Only `stream` emits these. A call that raises past the runtime (from host code in `around_tool_call`, say) gets no `ToolExecutionDone`, since the stream raises instead.

### ReasoningDelta

Emitted when reasoning/thinking content is streamed:

```ruby
event = Riffer::StreamEvents::ReasoningDelta.new("Let me think about ")
event.role     # => :assistant
event.content  # => "Let me think about "
```

### ReasoningDone

Emitted when one reasoning block is complete:

```ruby
part = Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: "Let me think about this step by step...", format: "mock-v1")
event = Riffer::StreamEvents::ReasoningDone.new(part)
event.role       # => :assistant
event.part       # => the ReasoningPart
event.part.text  # => "Let me think about this step by step..."
```

`part` is the [reasoning part](MESSAGES.md#reasoning) the preceding `ReasoningDelta` events added up to, and the agent loop accumulates it onto the assistant message. Adapters that cannot yet replay their reasoning emit it as a `:text` part with no `format`, so it is stored for display but never sent back to the provider.

### WebSearchStatus

Emitted during web search progress with status updates:

```ruby
event = Riffer::StreamEvents::WebSearchStatus.new("searching", query: "Ruby language")
event.role    # => :assistant
event.status  # => "searching"
event.query   # => "Ruby language"
event.url     # => nil
event.to_h    # => {role: :assistant, status: "searching", query: "Ruby language"}
```

The `url` and `query` attributes are optional and only included in `to_h` when present. Status values include `"in_progress"`, `"searching"`, `"completed"`, and `"open_page"`.

```ruby
# "open_page" status includes a url
event = Riffer::StreamEvents::WebSearchStatus.new("open_page", url: "https://example.com")
event.url   # => "https://example.com"
event.to_h  # => {role: :assistant, status: "open_page", url: "https://example.com"}
```

### WebSearchDone

Emitted when web search completes:

```ruby
event = Riffer::StreamEvents::WebSearchDone.new(
  "Ruby language",
  sources: [{title: "Ruby Programming", url: "https://ruby-lang.org"}]
)
event.role     # => :assistant
event.query    # => "Ruby language"
event.sources  # => [{title: "Ruby Programming", url: "https://ruby-lang.org"}]
event.to_h     # => {role: :assistant, query: "Ruby language", sources: [...]}
```

Contains the search query and an array of source hashes with `title` and `url` keys.

### ServerToolDone

Emitted when a block from a tool the provider ran itself (such as web search) is complete. It carries the block for replay; use `WebSearchStatus` and `WebSearchDone` to show progress.

```ruby
part = Riffer::Messages::Assistant::ServerToolPart.new(name: "web_search", kind: :call, data: "{...}", format: "anthropic-messages-v1")
event = Riffer::StreamEvents::ServerToolDone.new(part)
event.role  # => :assistant
event.part  # => the ServerToolPart
event.to_h  # => {role: :assistant, part: {name: "web_search", kind: :call, data: "{...}", format: "anthropic-messages-v1"}}
```

The agent loop adds `part` to the assistant message's [parts](MESSAGES.md#parts). Only Anthropic emits it today.

### GuardrailTripwire

Emitted when a guardrail blocks execution during streaming:

```ruby
agent.stream("Hello").each do |event|
  case event
  when Riffer::StreamEvents::GuardrailTripwire
    puts "Blocked by: #{event.guardrail_id}"
    puts "Reason: #{event.reason}"
    puts "Phase: #{event.phase}"  # :before or :after
  end
end
```

See [Guardrails](GUARDRAILS.md) for more information.

### GuardrailModification

Emitted when a guardrail transforms data during streaming:

```ruby
agent.stream("Hello").each do |event|
  case event
  when Riffer::StreamEvents::GuardrailModification
    puts "Modified by: #{event.guardrail_id}"
    puts "Phase: #{event.phase}"              # :before or :after
    puts "Changed: #{event.message_indices}"  # Array of affected indices
  end
end
```

See [Guardrails](GUARDRAILS.md) for more information.

### SkillActivation

Emitted when a skill is activated during streaming. Fired when the LLM calls the skill activation tool:

```ruby
agent.stream("Review this code").each do |event|
  case event
  when Riffer::StreamEvents::SkillActivation
    puts "[Skill activated: #{event.name}]"
  end
end
```

```ruby
event = Riffer::StreamEvents::SkillActivation.new("code-review")
event.role  # => :system
event.name  # => "code-review"
event.to_h  # => {role: :system, name: "code-review"}
```

See [Skills](SKILLS.md) for more information.

### Interrupt

Emitted when the agent loop is interrupted. This can happen in two ways:

- An `on_message` callback calls `agent.interrupt!` or `throw :riffer_interrupt` (reason is a String or `nil`).
- The `max_steps` limit is reached (reason is the Symbol `:max_steps`).

This is the streaming equivalent of `response.outcome.reason == :interrupted` (or `:max_steps`) in generate mode.

```ruby
# Callback interrupt with a string reason
event = Riffer::StreamEvents::Interrupt.new(reason: "needs approval")
event.role    # => :system
event.reason  # => "needs approval"
event.to_h    # => {role: :system, interrupt: true, reason: "needs approval"}

# Max steps interrupt with a symbol reason
event = Riffer::StreamEvents::Interrupt.new(reason: :max_steps)
event.reason  # => :max_steps
```

The `reason` is `nil` when `throw :riffer_interrupt` is called without a second argument.

```ruby
agent.stream("Hello").each do |event|
  case event
  when Riffer::StreamEvents::Interrupt
    puts "Loop was interrupted: #{event.reason}"
  end
end
```

After an interrupt, call `stream` again with a string to continue the loop. See [Agent Lifecycle — Resuming an Interrupted Loop](AGENT_LIFECYCLE.md#resuming-an-interrupted-loop) for details.

### TokenUsageDone

Emitted when token usage data is available at the end of a response:

```ruby
event = Riffer::StreamEvents::TokenUsageDone.new(token_usage: token_usage)
event.role                          # => :assistant
event.token_usage                   # => Riffer::Providers::TokenUsage
event.token_usage.input_tokens      # => 100
event.token_usage.output_tokens     # => 50
event.token_usage.total_tokens      # => 150
event.to_h                          # => {role: :assistant, token_usage: {input_tokens: 100, output_tokens: 50}}
```

Use this to track token consumption in real-time during streaming.

### FinishReasonDone

Emitted once near the end of the stream with the normalized reason the model finished (no ordering guarantee relative to `TokenUsageDone`):

```ruby
event = Riffer::StreamEvents::FinishReasonDone.new(finish_reason: :length, raw_finish_reason: "max_tokens", model: "gpt-5.4-mini-2026-03-17")
event.role               # => :assistant
event.finish_reason      # => :length (see Messages — Finish Reasons for the vocabulary)
event.raw_finish_reason  # => "max_tokens" (the provider's raw wire value, or nil)
event.model              # => "gpt-5.4-mini-2026-03-17" (the model the provider reported, or nil)
event.to_h               # => {role: :assistant, finish_reason: :length, raw_finish_reason: "max_tokens", model: "gpt-5.4-mini-2026-03-17"}
```

The agent loop stamps these values onto the accumulated assistant message's `finish_reason`, `finish_reason_raw` and `model`. `model` is nil when the provider doesn't report one, and the agent loop then uses the requested model (see [Messages — Response Model](MESSAGES.md#response-model)).

### ProviderMetadataDone

Emitted by a provider adapter that records [provider metadata](MESSAGES.md#provider-metadata), usually through `yield_provider_metadata` (see [Custom Providers — Provider Metadata](providers/CUSTOM_PROVIDERS.md#provider-metadata)). There is no ordering guarantee relative to the other done events. The built-in providers emit it only when their HTTP client [reports values from the response headers](providers/CUSTOM_PROVIDERS.md#from-response-headers), and then before any other event from that response:

```ruby
event = Riffer::StreamEvents::ProviderMetadataDone.new(provider_metadata: {"upstream" => "us-east-1"})
event.role               # => :assistant
event.provider_metadata  # => {"upstream" => "us-east-1"}
event.to_h               # => {role: :assistant, provider_metadata: {"upstream" => "us-east-1"}}
```

The agent loop puts this value on the accumulated assistant message's `provider_metadata`. If a stream emits more than one, their hashes are merged and a later event wins on a shared key.

## Incomplete Streams

If a provider's stream ends before its terminal event, the enumerator raises `Riffer::IncompleteStreamError` (a `Riffer::Error` subclass) instead of finishing normally, so a truncated or empty response is never returned as a complete message. Events already yielded before the raise were delivered as usual, but nothing from the failed step is added to the session: there is no partial assistant message to resume from, and messages from earlier completed steps (tool calls and their results) are untouched.

Every built-in provider that calls a model API does this.

The user prompt is added to the session before the run starts and stays there after the failure, so retry with `agent.stream` and no prompt. Passing the prompt again would add a second user turn.

```ruby
attempts = 0
prompt = "Tell me a story"
begin
  agent.stream(prompt).each do |event|
    print event.content if event.is_a?(Riffer::StreamEvents::TextDelta)
  end
rescue Riffer::IncompleteStreamError => e
  warn "stream ended early: #{e.message}"
  prompt = nil # already in the session; re-run on the existing history
  retry if (attempts += 1) < 3
  raise
end
```

## Streaming with Tools

When an agent uses tools during streaming, the flow is:

1. `TextDelta`, `ToolCallDelta` and `ToolCallDone` events stream in, in whatever order the model produces them. Text can come before, between or after tool calls.
2. If the response contained any text, one `TextDone` follows with the full text. A response that only calls tools has no `TextDone`.
3. Agent executes the tools: a `ToolExecutionStart` and a `ToolExecutionDone` per call, as each one starts and finishes
4. Agent sends results back to LLM
5. More text events stream in
6. Repeat until no more tool calls

> **Note:** When `web_search` is enabled, `WebSearchStatus` and `WebSearchDone` events may appear before text events as the provider performs a server-side search. Gemini sends its `WebSearchDone` after the text.

```ruby
agent.stream("What's the weather in Tokyo?").each do |event|
  case event
  when Riffer::StreamEvents::TextDelta
    print event.content
  when Riffer::StreamEvents::ToolCallDone
    puts "\n[#{event.name} requested]"
  when Riffer::StreamEvents::ToolExecutionStart
    ui.spinner(event.call_id, event.name)
  when Riffer::StreamEvents::ToolExecutionDone
    ui.finish(event.call_id, failed: !event.error.nil?, seconds: event.duration)
  when Riffer::StreamEvents::TextDone
    puts "\n"
  end
end
```

Tool results reach `session.on_message` only once the whole batch has run, so use the execution events to show which tools are still running.

## Complete Example

```ruby
class WeatherAgent < Riffer::Agent
  model 'openai/gpt-5-mini'
  instructions 'You are a weather assistant.'
  uses_tools [WeatherTool]
end

agent = WeatherAgent.new
text_buffer = ""

agent.stream("What's the weather in Tokyo and New York?").each do |event|
  case event
  when Riffer::StreamEvents::TextDelta
    print event.content
    text_buffer += event.content

  when Riffer::StreamEvents::TextDone
    # Final text available
    puts "\n---"
    puts "Complete response: #{event.content}"

  when Riffer::StreamEvents::ToolCallDelta
    # Could show "typing..." indicator

  when Riffer::StreamEvents::ToolCallDone
    puts "\n[Tool: #{event.name}(#{event.arguments})]"

  when Riffer::StreamEvents::ReasoningDelta
    # Show thinking process if desired
    print "[thinking] #{event.content}"

  when Riffer::StreamEvents::ReasoningDone
    puts "\n[reasoning complete]"

  when Riffer::StreamEvents::WebSearchStatus
    puts "[search: #{event.status}]"

  when Riffer::StreamEvents::WebSearchDone
    puts "[search complete: #{event.query}]"
    event.sources.each { |s| puts "  - #{s[:title]}: #{s[:url]}" }

  when Riffer::StreamEvents::Interrupt
    puts "\n[interrupted]"
  end
end
```

## Base Class

All events inherit from `Riffer::StreamEvents::Base`:

```ruby
class Riffer::StreamEvents::Base
  attr_reader :role

  def initialize(role: :assistant)
    @role = role
  end

  def to_h
    raise NotImplementedError
  end
end
```
