# Messages

Messages represent the conversation between users and the assistant. Riffer uses strongly-typed message objects to ensure consistency and type safety.

## Message Types

### System

System messages provide instructions to the LLM:

```ruby
msg = Riffer::Messages::System.new("You are a helpful assistant.")
msg.role     # => :system
msg.content  # => "You are a helpful assistant."
msg.to_h     # => {role: :system, content: "You are a helpful assistant."}
```

System messages are typically set via agent `instructions` and automatically prepended to conversations.

### User

User messages represent input from the user:

```ruby
msg = Riffer::Messages::User.new("Hello, how are you?")
msg.role     # => :user
msg.content  # => "Hello, how are you?"
msg.files    # => []
msg.to_h     # => {role: :user, content: "Hello, how are you?"}
```

User messages can include file attachments:

```ruby
file = Riffer::Messages::User::FilePart.from_path("photo.jpg")
msg = Riffer::Messages::User.new("Describe this image", files: [file])
msg.files    # => [#<Riffer::Messages::User::FilePart ...>]
msg.to_h     # => {role: :user, content: "Describe this image", files: [{...}]}
```

### Assistant

Assistant messages represent LLM responses, potentially including tool calls, token usage data, and the reason the model finished:

```ruby
# Text-only response
msg = Riffer::Messages::Assistant.new("I'm doing well, thank you!")
msg.role           # => :assistant
msg.content        # => "I'm doing well, thank you!"
msg.tool_calls     # => []
msg.token_usage    # => nil or Riffer::Providers::TokenUsage
msg.finish_reason      # => nil or a normalized Symbol (see below)
msg.finish_reason_raw  # => nil or the provider's raw wire value (e.g. "max_tokens")
msg.provider_metadata  # => {} or what the provider adapter recorded (see below)
msg.model              # => nil or the model id the provider reported (see below)

# Response with tool calls
msg = Riffer::Messages::Assistant.new("", tool_calls: [
  {id: "call_123", call_id: "call_123", name: "weather_tool", arguments: '{"city":"Tokyo"}'}
])
msg.tool_calls  # => [{id: "call_123", ...}]
msg.to_h        # => {role: :assistant, parts: [{part: :tool_call, ...}]}

# Accessing token usage data (when available from provider)
if msg.token_usage
  puts "Input tokens: #{msg.token_usage.input_tokens}"
  puts "Output tokens: #{msg.token_usage.output_tokens}"
  puts "Total tokens: #{msg.token_usage.total_tokens}"
end
```

#### Tool Calls

`Riffer::Messages::Assistant::ToolCall` is the normalized container riffer stores a requested tool invocation in. Each call carries `call_id` (the provider's identifier, passed back as the tool result's `tool_call_id`), `name`, and `arguments` (the JSON-encoded argument string exactly as the provider emitted it); `to_h` serializes all three.

```ruby
tool_call = Riffer::Messages::Assistant::ToolCall.new(call_id: "call_123", name: "weather_tool", arguments: '{"city":"Tokyo"}')
msg = Riffer::Messages::Assistant.new("", tool_calls: [tool_call])

msg.has_tool_calls?        # => true
msg.tool_calls.first.name  # => "weather_tool"
tool_call.to_h             # => {call_id: "call_123", name: "weather_tool", arguments: '{"city":"Tokyo"}'}
```

#### Token Usage Semantics

`TokenUsage` buckets carry the same meaning for every provider, regardless of how the provider reports its raw usage:

- `input_tokens` — every token entering the context window, including cache reads and writes.
- `output_tokens` — every token the model generated, including reasoning/thinking tokens.
- `cache_read_tokens` — the subset of `input_tokens` read from the provider's prompt cache; `nil` when the provider doesn't report it.
- `cache_write_tokens` — the subset of `input_tokens` written to the provider's prompt cache; `nil` when the provider doesn't report it.

The cache buckets are subsets of `input_tokens`, never additions to it — summing `input_tokens + cache_read_tokens` double-counts. `total_tokens` (input + output) matches the totals providers report on their dashboards.

- `cost` — the computed cost of the call, set when a [catalog](CATALOG.md#pricing) prices the model in use; `nil` when the model is unpriced. It's for observability, not billing. Run-level usage sums per-call costs through `TokenUsage#+`, so `response.token_usage.cost` is the total spend across the run, including what [tools report](TOOLS.md#reporting-token-usage) — but the sum is `nil` if any call in the run used an unpriced model, or a tool reported usage without a cost, rather than silently under-reporting.

`TokenUsage.sum` adds up usages from several messages, turns or runs. It skips `nil` entries and returns `nil` when no usage was reported:

```ruby
responses = ["Hello", "Tell me more"].map { |prompt| agent.generate(prompt) }
total = Riffer::Providers::TokenUsage.sum(responses.map(&:token_usage))
total&.total_tokens  # => 420
```

As with `+`, the total's `cost` is `nil` if any of the usages has no cost.

#### Finish Reasons

`finish_reason` carries the same meaning for every provider — each adapter maps its raw wire value (Anthropic's `end_turn`, OpenAI's response status, Gemini's `STOP`, …) into a normalized vocabulary:

| Value               | Meaning                                                                                                                      |
| ------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `:stop`             | The model finished its turn naturally (or hit a stop sequence).                                                              |
| `:length`           | Output was truncated at the max-token limit.                                                                                 |
| `:tool_calls`       | The model stopped to call tools.                                                                                             |
| `:content_filter`   | A provider safety system blocked or cut the response.                                                                        |
| `:context_window`   | Input plus output hit the model's context window; trim or compact history rather than raising `max_tokens`.                  |
| `:malformed_output` | The model's output was invalid, such as a broken tool call or a schema mismatch; retry or nudge rather than backing off.     |
| `:error`            | The provider reported an error finish.                                                                                       |
| `:other`            | A provider-specific value with no normalized equivalent.                                                                     |

`finish_reason` is `nil` when the provider doesn't report one. The provider's raw wire value travels alongside as `finish_reason_raw` on the message (round-tripped through `to_h` / `from_hash`), on the `FinishReasonDone` stream event, and as the `riffer.finish_reason.raw` trace attribute — for OpenRouter that is the upstream model's `native_finish_reason`, and for a failed OpenAI response it is the error code. The run's [outcome](AGENT_LIFECYCLE.md#responseoutcome) carries the same value, so you can detect truncation without parsing provider responses:

```ruby
response = agent.generate("Summarize this document")
retry_with_higher_limit if response.outcome.reason == :length
```

##### Rejected responses

When a response finishes as `:content_filter` or `:malformed_output`, it may be cut short, so the agent:

- doesn't run its tool calls.
- doesn't save it to the session or pass it to `on_message`. Its text and reasoning are on the returned [response](AGENT_LIFECYCLE.md#response-attributes).
- ends the run with that reason as its [outcome](AGENT_LIFECYCLE.md#responseoutcome).

The user message stays in the session, so calling `generate` without a prompt tries again. A provider may keep refusing while a declined request is in the history; remove it with [`session.remove`](AGENT_LIFECYCLE.md#mutating-history) to carry on without it.

When streaming, the events for the rejected response, including `ToolCallDone`, may already have been emitted.

#### Provider Metadata

`provider_metadata` is a `Hash[String, String]` the provider adapter fills in and riffer never reads. It is for facts only the adapter knows, such as which upstream service answered when the adapter proxies to another service or picks a region. The built-in providers leave it empty.

```ruby
msg = Riffer::Messages::Assistant.new("Hi", provider_metadata: {"upstream" => "us-east-1"})
msg.provider_metadata  # => {"upstream" => "us-east-1"}
msg.to_h               # => {role: :assistant, parts: [...], provider_metadata: {"upstream" => "us-east-1"}}
```

It is never sent to a model API. `to_h` writes it when it isn't empty and `from_hash` reads it back (symbol keys from `JSON.parse(str, symbolize_names: true)` become strings again), so it survives with saved history and your code can read it from earlier turns. `Session#update` keeps it unless you pass `provider_metadata:`, and `+` merges both messages' metadata, with the right-hand message winning on a shared key. For a custom adapter, see [Custom Providers — Provider Metadata](providers/CUSTOM_PROVIDERS.md#provider-metadata).

#### Response Model

`model` is the id the provider reported for the model that answered, which can differ from the one you asked for: the dated snapshot behind an alias, or the model a router picked. It is the bare provider id, without the `provider/` prefix.

```ruby
response = agent.generate("Hi")   # model "openai/gpt-5.4-mini"
response.model                    # => "gpt-5.4-mini-2026-03-17"
agent.session.messages.last.model # same value, saved with the message
```

| Provider                        | Where the id comes from                                                                                    |
| ------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| `openai`, Tier 2 providers      | `model` on the response                                                                                    |
| `openrouter`                    | `model` on the response or chunk (the model OpenRouter routed to)                                          |
| `anthropic`, `anthropic_vertex` | `model` on the message (`message_start` when streaming)                                                    |
| `gemini`, `google_cloud`        | `modelVersion`                                                                                             |
| `amazon_bedrock`                | Converse doesn't return one, so it is the requested id                                                     |
| `mock`                          | `stub_response(..., model:)` (see [Mock Provider](providers/MOCK_PROVIDER.md#stubbing-the-response-model)) |

When a provider doesn't report an id, `model` is the requested model id, so every assistant message an agent produces has one. `to_h` saves it and `from_hash` reads it; releases that predate it ignore the key when loading, so saved history stays compatible. When streaming, the reported id arrives on the `FinishReasonDone` event's `model` (see [Stream Events](STREAM_EVENTS.md#finishreasondone)), and the agent loop falls back to the requested id when it is nil.

#### Structured Output on Messages

When an agent has `structured_output` configured, the final assistant message stores the parsed hash directly. The message holds the parsed JSON, not the schema-validated result; schema validation is reported on `response.outcome` (see [Agent Lifecycle — response.outcome](AGENT_LIFECYCLE.md#responseoutcome)). The `structured_output?` predicate checks for a non-nil value:

```ruby
msg = Riffer::Messages::Assistant.new('{"sentiment":"positive"}', structured_output: {sentiment: "positive"})
msg.structured_output?    # => true
msg.structured_output     # => {sentiment: "positive"}

# When not provided, structured_output returns nil
msg = Riffer::Messages::Assistant.new('{"sentiment":"positive"}')
msg.structured_output?    # => false
msg.structured_output     # => nil
```

The `to_h` representation includes `structured_output` only when present:

```ruby
msg = Riffer::Messages::Assistant.new('{"sentiment":"positive"}', structured_output: {sentiment: "positive"})
msg.to_h  # => {role: :assistant, parts: [{part: :text, text: '{"sentiment":"positive"}'}], structured_output: {sentiment: "positive"}}
```

#### Reasoning

Reasoning models emit thinking blocks alongside their answer, and several providers require those blocks back on the next turn of a tool-calling loop. `Riffer::Messages::Assistant::ReasoningPart` is the normalized container riffer stores them in: a list of parts on the assistant message, in the order the provider emitted them.

```ruby
summary = Riffer::Messages::Assistant::ReasoningPart.new(type: :summary, text: "The user wants the answer.", format: "mock-v1")
opaque = Riffer::Messages::Assistant::ReasoningPart.new(type: :encrypted, data: "b3BhcXVl", format: "mock-v1")
msg = Riffer::Messages::Assistant.new("42", reasoning: [summary, opaque])

msg.reasoning?            # => true
msg.reasoning_text        # => "The user wants the answer."
msg.reasoning.first.type  # => :summary
```

A readable part next to an opaque one is the common shape, not a contrived one: OpenAI's Responses API returns a reasoning item as summary text plus an encrypted payload, and Anthropic pairs a `thinking` block with a `redacted_thinking` block when it redacts part of the chain of thought.

`reasoning:` takes `ReasoningPart`s; `Riffer::Messages::Base.from_hash` is what turns persisted hashes back into parts.

Each part carries:

| Field       | Type      | Description                                                                                                     |
| ----------- | --------- | --------------------------------------------------------------------------------------------------------------- |
| `type`      | `Symbol`  | One of `:text` (readable reasoning), `:summary` (a provider-condensed digest), `:encrypted` (an opaque payload) |
| `text`      | `String?` | The reasoning prose, for `:text` and `:summary` parts                                                           |
| `data`      | `String?` | The opaque payload, for `:encrypted` parts                                                                      |
| `signature` | `String?` | The provider's signature over the part, when it issues one                                                      |
| `id`        | `String?` | The provider's identifier for the part, when it issues one                                                      |
| `format`    | `String?` | The wire format, owned by the adapter that produced the part (e.g. `"anthropic-messages-v1"`)                   |

A `type` outside the three values raises `Riffer::ArgumentError`. `format` is a free string riffer never validates — it exists so an adapter can tell its own parts apart from another adapter's.

`reasoning?` is true when the message carries any part. `reasoning_text` joins the `text` of the `:text` and `:summary` parts with blank lines, skipping `:encrypted` parts, and is `nil` when there is nothing to join. The run's final assistant message projects its parts onto `response.reasoning` (see [Agent Lifecycle — Response Attributes](AGENT_LIFECYCLE.md#response-attributes)).

Parts round-trip through `to_h` / `from_hash` like every other message field, so an application that persists sessions can store and replay them. `to_h` writes each reasoning part as a [`parts`](#parts) entry tagged `part: :reasoning`, and each part omits the fields it doesn't carry:

```ruby
msg.to_h
# => {role: :assistant, parts: [
#      {part: :reasoning, type: :summary, text: "The user wants the answer.", format: "mock-v1"},
#      {part: :reasoning, type: :encrypted, data: "b3BhcXVl", format: "mock-v1"},
#      {part: :text, text: "42"}
#    ]}

Riffer::Messages::Base.from_hash(msg.to_h).reasoning  # => [ReasoningPart, ReasoningPart]
```

**The replay contract.** A provider adapter replays only the parts whose `format` it recognizes and silently skips the rest, so history that travelled through another provider is never rejected. A part with no `format` is never replayed; adapters that surface reasoning text but cannot yet send it back emit their parts that way, so the text is kept for display without risking a rejected request. Parts are never reordered, merged, or edited — riffer treats them as opaque, because the provider's signature covers their exact bytes.

An application that would rather not store reasoning can drop the reasoning entries of `parts` when it serializes:

```ruby
hash = msg.to_h
hash[:parts] = hash[:parts].reject { |part| part[:part] == :reasoning }
```

To drop parts from the in-memory session mid-run instead, `Session#update(id:, reasoning: [])` rewrites the message in place; it needs [message ids](#ids) enabled to address it.

#### Parts

`parts` is the assistant turn in the order the provider produced it. `content`, `tool_calls` and `reasoning` are views over it. Some providers interleave reasoning, server-side tools and text in one turn, and Anthropic needs the turn back in that order: Claude signs each thinking block over every block before it. Sending earlier turns back unchanged also keeps the model's own reasoning and search results, and keeps the prompt cache warm, since the history doesn't change between requests.

A part is one of:

| Class            | Holds                                                                                                                                  |
| ---------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| `TextPart`       | One stretch of answer text (`text`). `data` keeps the provider's block when it carries more than the text, such as Anthropic citations |
| `ReasoningPart`  | A thinking block (see [Reasoning](#reasoning))                                                                                         |
| `ToolCall`       | A function call riffer runs (see [Tool Calls](#tool-calls))                                                                            |
| `ServerToolPart` | A call (`kind: :call`) or result (`kind: :result`) of a tool the provider ran itself, such as web search                               |

`TextPart` carries:

| Field    | Type      | Description                                                                                            |
| -------- | --------- | ------------------------------------------------------------------------------------------------------ |
| `text`   | `String`  | The answer text                                                                                        |
| `data`   | `String?` | The provider's whole block as JSON, kept when it carries more than the text (e.g. Anthropic citations) |
| `format` | `String?` | The wire format of `data`, owned by the adapter that produced it                                       |

`ServerToolPart` carries:

| Field    | Type      | Description                                                                                   |
| -------- | --------- | --------------------------------------------------------------------------------------------- |
| `name`   | `String`  | The tool's name (e.g. `"web_search"`)                                                         |
| `kind`   | `Symbol`  | `:call` or `:result`                                                                          |
| `data`   | `String`  | The provider's block as JSON, unchanged                                                       |
| `id`     | `String?` | The provider's identifier, shared by a call and its result                                    |
| `format` | `String?` | The wire format, owned by the adapter that produced the part (e.g. `"anthropic-messages-v1"`) |

A `kind` outside `:call` and `:result` raises `Riffer::ArgumentError`.

```ruby
msg = Riffer::Messages::Assistant.new(parts: [
  Riffer::Messages::Assistant::TextPart.new("Let me check. "),
  Riffer::Messages::Assistant::ServerToolPart.new(name: "web_search", kind: :call, id: "srvtoolu_1", data: "{...}", format: "anthropic-messages-v1"),
  Riffer::Messages::Assistant::ServerToolPart.new(name: "web_search", kind: :result, id: "srvtoolu_1", data: "{...}", format: "anthropic-messages-v1"),
  Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: "", signature: "CAQS...", format: "anthropic-messages-v1"),
  Riffer::Messages::Assistant::TextPart.new("The latest stable Ruby version is 4.0.9.")
])

msg.content     # => "Let me check. The latest stable Ruby version is 4.0.9."
msg.reasoning   # => [ReasoningPart]
msg.reasoning?  # => true; server tool parts don't count as reasoning
```

- `content` joins the text parts with no separator.
- `Assistant.new(content, tool_calls:, reasoning:)` builds the parts in a fixed order: reasoning, then `content` as one text part (none when empty), then tool calls.
- Passing `parts:` together with `content`, `tool_calls:` or `reasoning:` raises `Riffer::ArgumentError`.
- `ServerToolPart#data` holds the provider's block as JSON, unchanged. It follows the same replay contract as reasoning: only the adapter that recognizes its `format` sends it back, and other adapters skip it. The same goes for a `TextPart` that carries `data`; other adapters send its `text`.

`to_h` writes the turn as a `parts` key, so it keeps the order, the server tool parts and the `data` of text parts. Each entry is the part's own hash plus a `part` tag (`:text`, `:reasoning`, `:tool_call` or `:server_tool`). It doesn't write `content`, `tool_calls` or `reasoning`; read those from the message:

```ruby
msg.to_h
# => {role: :assistant, parts: [
#      {part: :text, text: "Let me check. "},
#      {part: :server_tool, name: "web_search", kind: :call, data: "{...}", id: "srvtoolu_1", format: "anthropic-messages-v1"},
#      ...
#    ]}

{content: msg.content, tool_calls: msg.tool_calls.map(&:to_h), reasoning: msg.reasoning.map(&:to_h)}
```

`from_hash` reads this shape and the older one with `content`, `tool_calls` and `reasoning` keys, so stored sessions still load. Rebuilt from the older shape, the turn is in the fixed order, without server tool parts or the `data` of text parts. A hash with `parts` and a non-nil `content`, or a non-empty `tool_calls` or `reasoning`, raises `Riffer::ArgumentError`.

**Editing a turn.** Riffer sends the parts back as they are. When you change a turn's text (in an output guardrail, or with `Session#update`), keeping the rest of the turn consistent is up to you:

- Drop that turn's reasoning parts. They were signed over the old text, so Anthropic would reject them or drop them silently, and they may still hold the text you removed.
- Keep server tool parts and tool calls, so the model doesn't search again and tool results keep their call.
- Put the new text after the last server tool part and before the first tool call.

```ruby
def redact(message, text)
  kept = message.parts.reject do |part|
    part.is_a?(Riffer::Messages::Assistant::ReasoningPart) || part.is_a?(Riffer::Messages::Assistant::TextPart)
  end
  index = kept.index { |part| part.is_a?(Riffer::Messages::Assistant::ToolCall) } || kept.length
  parts = kept.insert(index, Riffer::Messages::Assistant::TextPart.new(text))

  Riffer::Messages::Assistant.new(
    parts: parts,
    id: message.id,
    token_usage: message.token_usage,
    finish_reason: message.finish_reason,
    finish_reason_raw: message.finish_reason_raw,
    provider_metadata: message.provider_metadata,
    model: message.model
  )
end
```

`Assistant.new(text)` and `Session#update(id:, content:)` don't follow these rules. They rebuild the turn in the fixed order, which keeps the reasoning and drops server tool parts. Use `Session#update(id:, parts:)` to replace the parts as given.

### Tool

Tool messages contain the results of tool executions:

```ruby
msg = Riffer::Messages::Tool.new(
  "The weather in Tokyo is 22C and sunny.",
  tool_call_id: "call_123",
  name: "weather_tool"
)
msg.role          # => :tool
msg.content       # => "The weather in Tokyo is 22C and sunny."
msg.tool_call_id  # => "call_123"
msg.name          # => "weather_tool"
msg.error?        # => false

# Error result
msg = Riffer::Messages::Tool.new(
  "API rate limit exceeded",
  tool_call_id: "call_123",
  name: "weather_tool",
  error: "API rate limit exceeded",
  error_type: :execution_error
)
msg.error?      # => true
msg.error       # => "API rate limit exceeded"
msg.error_type  # => :execution_error
```

A tool that [reports its own token usage](TOOLS.md#reporting-token-usage) has it recorded in `token_usage` (`nil` otherwise). `to_h` includes the key only when it's set, and `from_hash` reads it back, so usage you total from saved messages can include it; releases that predate it ignore the key when loading:

```ruby
msg = Riffer::Messages::Tool.new(
  "The report covers Q3 revenue.",
  tool_call_id: "call_789",
  name: "summarise_tool",
  token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50)
)
msg.token_usage.total_tokens  # => 150
msg.to_h[:token_usage]        # => {input_tokens: 100, output_tokens: 50}
```

A tool result that [loaded deferred tools](TOOLS.md#loading-deferred-tools-experimental) records each loaded tool in `loaded_tools` (`[]` otherwise) as a `Riffer::Messages::Tool::LoadedTool`: a snapshot of its `name`, `description` and `parameters` (its parameters' JSON Schema) taken when it loaded. The [gateway strategy](TOOLS.md#the-gateway-strategy) describes a load from this snapshot, so a later change to the tool's definition doesn't change what the earlier result says, while new calls run against the current definition; see [History and config](TOOLS.md#history-and-config). `to_h` includes the key only when it isn't empty, and `from_hash` reads it back, so the loaded set and its definitions travel with the history:

```ruby
msg = Riffer::Messages::Tool.new(
  "",
  tool_call_id: "call_456",
  name: "connect_calendar",
  loaded_tools: [ListEvents, CreateEvent].map { |tool| Riffer::Messages::Tool::LoadedTool.from_tool(tool) }
)
msg.loaded_tools.map(&:name)  # => ["list_events", "create_event"]
msg.to_h[:loaded_tools]       # => [{name: "list_events", description: "Lists calendar events", parameters: {type: "object", ...}}, ...]
```

## File Parts

`Riffer::Messages::User::FilePart` represents a file attachment (image or document) that can be included with user messages.

### Supported Media Types

**Images**: `image/jpeg`, `image/png`, `image/gif`, `image/webp`

**Documents**: `application/pdf`, `text/plain`, `text/csv`, `text/html`

### Creating File Parts

```ruby
# From a file path (reads eagerly, detects media type from extension)
file = Riffer::Messages::User::FilePart.from_path("photo.jpg")
file.media_type  # => "image/jpeg"
file.filename    # => "photo.jpg"
file.image?      # => true

# From a URL (stored directly, resolved lazily if provider needs bytes)
file = Riffer::Messages::User::FilePart.from_url("https://example.com/doc.pdf")
file.url?        # => true
file.document?   # => true

# From base64 data
file = Riffer::Messages::User::FilePart.new(media_type: "image/png", data: base64_string, filename: "chart.png")

# From raw bytes (no base64 needed)
file = Riffer::Messages::User::FilePart.new(media_type: "application/pdf", bytes: File.binread("report.pdf"), filename: "report.pdf")

# With an expected sha256 checksum of the file's contents
file = Riffer::Messages::User::FilePart.from_url(
  "https://example.com/doc.pdf",
  sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
)
file.sha256  # => "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
```

`sha256:` accepts a 64-character hex digest (case-insensitive; normalized to lowercase). Raises `Riffer::ArgumentError` on any other format.

`sha256` is metadata only: riffer carries it and never checks it. Check it in a custom downloader or an `:after_files_download` guardrail; see [File Downloads](CONFIGURATION.md#sha256).

`bytes:` takes the raw file content as a String and keeps that String as given, without copying it, so don't change it afterwards. It can't be combined with `data:` (raises `Riffer::ArgumentError`). Providers that send raw bytes, such as Amazon Bedrock, use it directly; providers that need base64 encode it for you.

A file can carry a `url:` alongside `data:` or `bytes:`. The inline content always wins: it's what riffer sends to the provider, and the URL is never downloaded.

### Saving and Loading Files

`to_h` leaves out file content that didn't come from `data:`: downloaded content and `bytes:` content are never included. What a saved file keeps depends on how it was built:

| Built with          | `to_h` keeps                               | `from_hash` loads               |
| ------------------- | ------------------------------------------ | ------------------------------- |
| `url:`              | `url`, `media_type`, `filename`, `sha256`  | A URL file                      |
| `data:`             | `data`, `media_type`, `filename`, `sha256` | A base64 file                   |
| `bytes:` and `url:` | `url`, `media_type`, `filename`, `sha256`  | A URL file                      |
| `bytes:`            | `media_type`, `filename`, `sha256`         | A file without content or a URL |

Your app supplies the content of a file loaded without it, through the [downloader](CONFIGURATION.md#custom-downloaders). In an agent run, a file without content goes to `config.files.downloader` whatever the provider takes, URLs included, and riffer sends the bytes it returns inline. Look the file up in your own storage by its `sha256`, and hand every other file to the default downloader. `filename` is free text that comes back from your storage, so never use it as a path or storage key without sanitising it:

```ruby
class StoredFileDownloader < Riffer::Files::Downloader
  def initialize(store:)
    super()
    @store = store
  end

  def call(files)
    downloaded = super(files.select(&:url?)).each
    files.map { |file| file.url? ? downloaded.next : @store.read(file.sha256) }
  end
end

Riffer.configure do |config|
  config.files.allow_downloads = true
  config.files.downloader = StoredFileDownloader.new(store: MyStore)
end

file = Riffer::Messages::User::FilePart.new(bytes: pdf, media_type: "application/pdf", filename: "report.pdf",
                                            sha256: Digest::SHA256.hexdigest(pdf))
saved = Riffer::Messages::User.new("Summarise this", files: [file]).to_h
# => {role: :user, content: "Summarise this", files: [{media_type: "application/pdf", filename: "report.pdf", sha256: "..."}]}

loaded = Riffer::Messages::Base.from_hash(saved)
loaded.files.first.url  # => nil
```

The default downloader raises `Riffer::FileDataMissingError` for a file without content, and so does a provider called directly with one, or given one the downloader skipped.

A `bytes:` file built without `sha256` or `filename` saves as just its `media_type`, leaving your app nothing to look it up by. Set `sha256:` on a `bytes:` file you plan to save.

A hash with neither `url` nor `media_type` raises `Riffer::ArgumentError`.

### Hash Shorthand

When passing files to agents or messages, hashes are automatically converted:

```ruby
# Path shorthand
{path: "photo.jpg"}

# URL shorthand (media_type auto-detected from extension, or provide explicitly)
{url: "https://example.com/photo.jpg"}
{url: "https://example.com/file", media_type: "application/pdf"}
{url: "https://example.com/file", media_type: "application/pdf", sha256: "e3b0c4..."}

# Data shorthand
{data: base64_string, media_type: "image/png", filename: "chart.png"}

# Bytes shorthand
{bytes: raw_string, media_type: "application/pdf", filename: "report.pdf"}
```

### Predicates

```ruby
file.image?     # true for image/* media types
file.document?  # true for non-image media types
file.text?      # true for text/* media types
file.url?       # true when source was a URL
```

`file.extension` returns the first extension registered for the media type, such as `".jpg"` for `image/jpeg`.

## Using Messages with Agents

### String Prompts

The simplest way to interact with an agent:

```ruby
agent = MyAgent.new
response = agent.generate("Hello!")
```

This creates a `User` message internally.

### Message Arrays

For multi-turn conversations restored from persisted state, construct a `Riffer::Agent::Session` with the message history and hand it to a new agent:

```ruby
session = Riffer::Agent::Session.new(messages: [
  Riffer::Messages::User.new("What's the weather?"),
  Riffer::Messages::Assistant.new("I'll check that for you."),
  Riffer::Messages::User.new("Thanks, I meant in Tokyo specifically.")
])

agent = MyAgent.new(session: session)
response = agent.generate   # session already carries the last user turn
```

`Riffer::Agent::Session.new(messages:)` accepts `Riffer::Messages::Base` objects. If your persistence layer hands back hashes, normalize them first via `Riffer::Messages::Base.from_hash` (which dispatches on `:role`, then on the `:type` of an [app-defined message](#app-defined-messages)), a role's own `from_hash` such as `Riffer::Messages::User.from_hash` when you always want that class, or your own adapter.

The session copies the array it's given, here and in `session.set`, so adding, updating or removing messages never changes your array.

### Accessing Message History

Conversation state lives on `agent.session` — a `Riffer::Agent::Session` instance. After calling `generate` or `stream`, access the full conversation:

```ruby
agent = MyAgent.new
agent.generate("Hello!")

agent.session.messages.each do |msg|
  puts "[#{msg.role}] #{msg.content}"
end
# [system] You are a helpful assistant.
# [user] Hello!
# [assistant] Hi there! How can I help you today?
```

`Riffer::Agent::Session` includes `Enumerable`, so `find`, `select`, `count`, `reverse_each` etc. work directly on the session without going through `.messages`.

## Tool Call Structure

Tool calls in assistant messages have this structure:

```ruby
{
  id: "item_123",       # Item identifier
  call_id: "call_456",  # Call identifier for response matching
  name: "weather_tool", # Tool name
  arguments: '{"city":"Tokyo"}'  # JSON string of arguments
}
```

When creating tool result messages, use the `id` as `tool_call_id`.

## Message Emission

Agents can emit messages as they're added during generation via the `on_message` callback. This is useful for persistence or real-time logging. Only agent-generated messages (Assistant, Tool) are emitted—not inputs (System, User).

See [Agent Lifecycle - on_message](AGENT_LIFECYCLE.md#on_message) for details.

## Consecutive Message Merging

Before messages reach a provider adapter, Riffer merges consecutive messages that share the same role into a single message. This guarantees every provider receives an identical message list, regardless of how it handles consecutive same-role messages internally.

Without this step, the same model can receive different input depending on the provider. Anthropic's API silently merges consecutive user messages server-side, while Bedrock and Gemini reject them outright. Normalizing at the Riffer level removes that divergence.

### Merge rules

| Message type | Content              | Auxiliary data                                   | Merged?                                  |
| ------------ | -------------------- | ------------------------------------------------ | ---------------------------------------- |
| `System`     | Joined with `"\n\n"` | —                                                | Yes                                      |
| `User`       | Joined with `"\n\n"` | `files` arrays concatenated                      | Yes                                      |
| `Assistant`  | Joined with `"\n\n"` | `tool_calls` and `reasoning` arrays concatenated | Yes                                      |
| `Tool`       | —                    | —                                                | Never (each has a unique `tool_call_id`) |

When either assistant message has [parts](#parts) its fields can't rebuild, the merged message concatenates the two `parts` lists instead, with a `"\n\n"` text part between the texts.

### Example

When a context message is injected before the user's turn, two consecutive user messages are merged into one:

```ruby
session = Riffer::Agent::Session.new(messages: [
  Riffer::Messages::System.new("You are a code reviewer."),
  Riffer::Messages::User.new("The repository uses RSpec for testing."),
  Riffer::Messages::User.new("Review this pull request.")
])

MyAgent.new(session: session).generate
# The provider receives two messages:
#   1. System  — "You are a code reviewer."
#   2. User    — "The repository uses RSpec for testing.\n\nReview this pull request."
```

The merged message is always a plain role class, even when one of the originals is an [app-defined message](#app-defined-messages).

Merging happens at serialization time only. The session's `messages` array still contains the original separate messages for logging, evals, and debugging.

## IDs

Every message carries an optional `id` attribute. By default ids are disabled (`message.id` returns `nil` and `:id` is omitted from `to_h`). Enable them globally by setting `Riffer.config.message_id_strategy`:

```ruby
Riffer.configure { |c| c.message_id_strategy = :uuidv7 }

msg = Riffer::Messages::User.new("Hello")
msg.id     # => "0195a2e1-..." (auto-generated UUIDv7)
msg.to_h   # => {role: :user, content: "Hello", id: "0195a2e1-..."}
```

Supported strategies: `:none` (default), `:uuid`, `:uuidv7`. See [Configuration — Message ID Strategy](CONFIGURATION.md#message-id-strategy) for the full reference.

Ids pass through to subclass constructors via an `id:` kwarg and are preserved when set explicitly:

```ruby
msg = Riffer::Messages::Assistant.new("Done.", id: "reply-42")
msg.id  # => "reply-42"
```

When seeding an agent with existing conversation history and the strategy is enabled, every seeded message must include an id — Riffer raises `Riffer::ArgumentError` on missing ids rather than fabricating them.

## Base Class

All messages inherit from `Riffer::Messages::Base`:

```ruby
class Riffer::Messages::Base
  attr_reader :content, :id

  def initialize(content, id: nil)
    @content = content
    @id = id || generate_id  # uses Riffer.config.message_id_strategy
  end

  def role
    raise NotImplementedError
  end

  def to_h
    hash = {role: role, content: content}
    hash[:id] = id unless id.nil?
    hash
  end
end
```

Subclasses implement `role` and optionally extend `to_h` with additional fields. `Assistant` writes `parts` in place of `content`.

## App-Defined Messages

Subclass a role's class to carry your own kind of message, such as a user message your app adds itself. Set an `identifier` so it loads back as your class after saving:

```ruby
class Note < Riffer::Messages::User
  identifier "note"

  attr_reader :source

  def self.from_hash(msg)
    new(msg[:content], id: msg[:id], source: msg[:source])
  end

  def initialize(content, source:, id: nil)
    super(content, id: id)
    @source = source
  end

  def to_h
    super.merge(source: source)
  end
end

saved = Note.new("The build finished.", source: "ci").to_h
# => {role: :user, content: "The build finished.", type: "note", source: "ci"}

Riffer::Messages::Base.from_hash(saved)  # => #<Note ...>
```

`to_h` writes the identifier as `type`, and `Riffer::Messages::Base.from_hash` uses it to pick the class. A subclass with fields of its own adds them in `to_h` and reads them in `from_hash`. That `from_hash` replaces the role's own, so it also has to read any of the role's fields you use, such as `files`. A subclass with no extra fields only needs the `identifier`.

Providers treat the message like any other with its role, and your own fields are never sent to the model.

- Without an `identifier`, a subclass is saved without a `type` and loads back as its role's class.
- A `type` that matches no class loads as the role's class, without your fields. Load your message classes before you load history: an autoloaded class can't be found until something references it.
- Only a direct subclass of `System`, `User`, `Assistant` or `Tool` can set an `identifier`; any other class raises `Riffer::ArgumentError`. To share code between messages, use a module.
- Two subclasses of the same role with one identifier raise `Riffer::DuplicateIdentifierError` when a message of that role is loaded.
- An anonymous class is found only after you register it on its role's class, as in `Riffer::Messages::User.register(klass)`. This works the same as [registering a tool](TOOLS.md#registering-a-tool-explicitly).
- `agent.session.update` rebuilds a `User`, `Assistant` or `Tool` subclass as its role's class. To edit one and keep its type, replace it in `agent.session.messages`.

## Editing history after the fact

The session's `messages` array is mutable, but the message value objects themselves are immutable. To edit recorded history — truncate an assistant message, rewrite a tool result, fill an orphan `tool_use` — use the mutators on `agent.session` (`update`, `remove`). Each one enforces the `tool_use` ↔ `tool_result` invariant. See [Mutating history](AGENT_LIFECYCLE.md#mutating-history) for the full list.
