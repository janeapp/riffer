# Creating Custom Providers

You can create custom providers to connect Riffer to other LLM services. These are [Tier 3](../STABILITY.md#tier-3) providers: you maintain and test them yourself.

## Basic Structure

Extend `Riffer::Providers::Base`, implement `build_client` and the six required hook methods:

```ruby
class Riffer::Providers::MyProvider < Riffer::Providers::Base
  private

  # Client hook — see "Client resolution" below.

  def build_client
    MyProviderClient.new(api_key: ENV['MY_PROVIDER_API_KEY'])
  end

  # Hook methods (matching base.rb order)

  def build_request_params(request)
    tools = request.options[:tools]

    params = {
      model: request.model,
      messages: convert_messages(request.messages),
      **request.options.except(:tools, :tags)
    }

    if tools && !tools.empty?
      params[:tools] = tools.map { |t| convert_tool(t) }
    end

    params
  end

  def execute_generate(params, request:)
    client.generate(**params)
  end

  def execute_stream(params, yielder, request:)
    client.stream(**params) do |chunk|
      case chunk.type
      when :text
        yielder << Riffer::StreamEvents::TextDelta.new(chunk.content)
      when :text_done
        yielder << Riffer::StreamEvents::TextDone.new(chunk.content)
      when :tool_call
        yielder << Riffer::StreamEvents::ToolCallDone.new(
          item_id: chunk.id,
          call_id: chunk.id,
          name: chunk.name,
          arguments: chunk.arguments
        )
      end
    end
  end

  def extract_token_usage(response, request:)
    usage = response.usage
    return nil unless usage

    Riffer::Providers::TokenUsage.new(
      input_tokens: usage.input_tokens,
      output_tokens: usage.output_tokens
    )
  end

  def extract_content(response, request:)
    response.text || ""
  end

  def extract_tool_calls(response, request:)
    return [] unless response.tool_calls

    response.tool_calls.map do |tc|
      Riffer::Messages::Assistant::ToolCall.new(
        call_id: tc.id,
        name: tc.name,
        arguments: tc.arguments
      )
    end
  end

  # Helper methods (provider-specific)

  def convert_messages(messages)
    messages.map do |msg|
      case msg
      when Riffer::Messages::System
        {role: "system", content: msg.content}
      when Riffer::Messages::User
        {role: "user", content: msg.content}
      when Riffer::Messages::Assistant
        convert_assistant(msg)
      when Riffer::Messages::Tool
        {role: "tool", tool_call_id: msg.tool_call_id, content: msg.content}
      end
    end
  end

  def convert_assistant(msg)
    {role: "assistant", content: msg.content, tool_calls: msg.tool_calls}
  end

  def convert_tool(tool)
    {
      name: tool.name,
      description: tool.description,
      parameters: tool.parameters_schema
    }
  end
end
```

The base class builds the assistant message from the response: `extract_content` returns its text, `extract_tool_calls` its tool calls, and `extract_token_usage` its token usage. Optional hooks fill in the rest: [finish reason](#finish-reasons), [reasoning](#reasoning), [response model](#response-model) and [provider metadata](#provider-metadata). To return the response's blocks in the order they came, override [`extract_parts`](#ordered-parts) instead of `extract_content` and `extract_tool_calls`.

## The Request

Every hook above except `build_client` gets the call it is running for as a `Riffer::Providers::Request`: `build_request_params` as its only argument, the others as the `request:` keyword. It can't be changed; `request.with(options: ...)` returns a copy, which is how an override passes a changed request to `super`.

| Attribute  | What it holds                                                                                                                   |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------- |
| `messages` | The messages to send, as `Riffer::Messages` objects.                                                                            |
| `model`    | The model name, without the provider prefix.                                                                                    |
| `options`  | The caller's options, such as `:temperature`, with the tools to send under `:tools` and the call's [tags](#tags) under `:tags`. |

Read what a hook needs from the request, not from instance variables you set in another hook. One provider instance can run several calls at once, and a stream is read after `stream_text` returns, so an instance variable may already belong to another call.

## Client resolution

An agent that gets its provider from its model prefix builds it with `provider_class.new`, so every argument your `initialize` takes needs a default. An agent can also be given an instance you built, with [`provider`](../AGENTS.md#provider). `Riffer::Providers::Base` accepts `client:` and `catalog:` (see [Provider constructor arguments](../CONFIGURATION.md#provider-constructor-arguments)) and provides a private `client` method for your `execute_generate`/`execute_stream` to call. It resolves, in order:

1. **The `client:` argument** — a client instance, or a no-argument `Proc` resolved on **every** call.
2. **A memoized client** from `build_client` — implement this hook to build your SDK client from your own configuration or environment.

To read a client off your own configuration, make it the default for `client:`:

```ruby
class Riffer::Providers::MyProvider < Riffer::Providers::Base
  def initialize(client: MyProviderConfig.client, **)
    super
  end
end
```

This gives your provider the same "works out of the box, bring your own client in production" behavior as the built-ins. See [Configuration → Provider Clients](../CONFIGURATION.md#provider-clients).

## Using depends_on

For lazy loading of external gems:

```ruby
class Riffer::Providers::MyProvider < Riffer::Providers::Base
  def initialize(client: nil, catalog: nil)
    super
    depends_on "my_provider_gem"  # Only loaded when provider is used
  end

  private

  def build_client
    ::MyProviderGem::Client.new(api_key: ENV["MY_PROVIDER_API_KEY"])
  end
end
```

## Registering Your Provider

Register your provider under an identifier to select it by model prefix. An agent that sets its [`provider`](../AGENTS.md#provider) only needs this for the provider's [catalog](../CATALOG.md#lookup) entries, such as its pricing.

```ruby
Riffer::Providers::Repository.register(:my_provider) { Riffer::Providers::MyProvider }
```

The block resolves the provider class lazily, so it need not be loaded at registration time. Registration is idempotent — re-registering the same identifier replaces the previous factory — and a custom registration takes precedence over a built-in sharing the identifier, which lets you route an existing prefix (e.g. `openai`) through your own backend. Both `find` and `key_for` (used for [catalog](../CATALOG.md) keys) honor the registration. Remove one with `Riffer::Providers::Repository.unregister(:my_provider)`.

Register during application boot — from a Rails initializer or equivalent — before you start handling requests. The registry is not synchronized for concurrent mutation, so treat registration as a one-time setup step rather than something you do from a live request path.

## Using Your Provider

```ruby
class MyAgent < Riffer::Agent
  model 'my_provider/model-name'
end
```

## Anthropic-Compatible Endpoints

For a service that speaks the Anthropic Messages API, subclass `Riffer::Providers::AnthropicCompatible::MessagesAPI` instead of `Base`. It brings the request building, response parsing and streaming of the Anthropic provider; you supply the client.

Requests send `max_tokens: 16000` unless the caller sets it. Set it explicitly for a model with a lower output limit.

An endpoint that takes a bearer key can use `Riffer::Providers::Anthropic::Client` with its own `base_url`, and a `label` so its errors name the vendor. For other auth, subclass `Riffer::HTTP::Client`:

```ruby
class AcmeClaude < Riffer::Providers::AnthropicCompatible::MessagesAPI
  class Client < Riffer::HTTP::Client
    def initialize(api_key:, connection: nil)
      super(connection: connection)
      @api_key = api_key
    end

    private

    def url_for(path) = "https://llm.acme.example/#{path}"
    def headers = { "api-key" => @api_key }
    def error_label = "Acme"
  end

  private

  def build_client
    Client.new(api_key: ENV.fetch("ACME_API_KEY"))
  end

  # Only when the endpoint differs from POST v1/messages with the standard body:
  def messages_path(model, stream:) = "models/#{model}:#{stream ? 'streamRawPredict' : 'rawPredict'}"
  def request_body(params, stream:) = { anthropic_version: "acme-2025-01-01", **super.except(:model) }
end

Riffer::Providers::Repository.register(:acme) { AcmeClaude }
```

`messages_path` returns the path relative to the client's base URL; `request_body` returns the JSON body actually sent, and by default adds `stream: true` when streaming. Read credentials from your own configuration or environment in `build_client`, never from `ANTHROPIC_API_KEY`, so an Anthropic key is never sent to another vendor.

## OpenAI-Compatible Endpoints

For a service that speaks an OpenAI API, subclass one of two bases instead of `Base`, one per API:

- **`Riffer::Providers::OpenAICompatible::ResponsesAPI`** for the Responses API. It's the API the OpenAI provider uses, and it brings encrypted reasoning that's replayed across turns, native [deferred tool](#deferred-tools-experimental) loading and web search, where the vendor supports them. Pick it when the vendor offers a stable Responses API.
- **`Riffer::Providers::OpenAICompatible::ChatCompletionsAPI`** for the Chat Completions API. It's the API most OpenAI-compatible vendors offer, and the one OpenRouter uses. Pick it where a vendor's Responses API is missing or in beta.

### Responses API

`ResponsesAPI` brings the request building, response parsing and streaming of the OpenAI provider, without OpenAI's own request fields, and needs no OpenAI gem; you supply the client and a reasoning format. An endpoint that takes a bearer key can use `Riffer::Providers::OpenAI::Client` with its own `base_url`, and a `label` so its errors name the vendor. For other auth, subclass `Riffer::HTTP::Client`, as in the [Anthropic example](#anthropic-compatible-endpoints):

```ruby
class AcmeGPT < Riffer::Providers::OpenAICompatible::ResponsesAPI
  private

  def build_client
    Riffer::Providers::OpenAI::Client.new(
      api_key: ENV.fetch("ACME_API_KEY"), base_url: "https://llm.acme.example/v1", label: "Acme"
    )
  end

  def reasoning_format = "acme-responses-v1"

  # Only when the endpoint differs from POST <base_url>/responses with the standard body:
  def responses_path(model, stream:) = "deployments/#{model}/responses"
  def request_body(params, stream:) = super.except(:model)
end

Riffer::Providers::Repository.register(:acme) { AcmeGPT }
```

`responses_path` returns the path relative to the client's base URL; `request_body` returns the JSON body actually sent, and by default adds `stream: true` when streaming. Read credentials from your own configuration or environment in `build_client`, never from `OPENAI_API_KEY`, so an OpenAI key is never sent to another vendor. `reasoning_format` tags the reasoning parts the provider captures, and only parts carrying it are replayed, because a vendor resolves only the reasoning items it produced. Override these hooks where the request differs from the base:

| Hook                       | Default                                           | Override to                                                        |
| -------------------------- | ------------------------------------------------- | ------------------------------------------------------------------ |
| `reasoning_params(effort)` | `{ reasoning: { effort:, summary: "auto" } }`     | send the `reasoning` option in the vendor's own fields             |
| `user_id_params(user_id)`  | `{}`: the `user_id` tag goes in `metadata` only   | also send it in a vendor field (OpenAI: `safety_identifier`)       |
| `web_search_tool(options)` | raises `Riffer::ArgumentError`                    | return the vendor's web search tool (OpenAI: `web_search_preview`) |
| `native_deferred_tools?`   | `false`: deferred tools need the gateway strategy | `true` when the vendor accepts `additional_tools` input items      |

### Chat Completions API

`ChatCompletionsAPI` brings the message, tool and file conversion, response and stream parsing, finish reasons, token usage and structured output of the OpenRouter provider, without OpenRouter's own request fields, and needs no OpenAI gem; you supply the client. An endpoint that takes a bearer key can use `Riffer::Providers::OpenAI::Client` with its own `base_url`, and a `label` so its errors name the vendor. For other auth, subclass `Riffer::HTTP::Client`, as in the [Anthropic example](#anthropic-compatible-endpoints):

```ruby
class AcmeChat < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  private

  def build_client
    Riffer::Providers::OpenAI::Client.new(
      api_key: ENV.fetch("ACME_API_KEY"), base_url: "https://llm.acme.example/v1", label: "Acme"
    )
  end

  # Only when the vendor takes a model's reasoning back:
  def reasoning_format = "acme-chat-v1"

  # Only when the endpoint differs from POST <base_url>/chat/completions with the standard body:
  def chat_completions_path(model, stream:) = "deployments/#{model}/chat/completions"
  def request_body(params, stream:) = super.except(:model)
end

Riffer::Providers::Repository.register(:acme) { AcmeChat }
```

`chat_completions_path` returns the path relative to the client's base URL; `request_body` returns the JSON body actually sent, and by default adds `stream: true` when streaming. Read credentials from your own configuration or environment in `build_client`, never from `OPENAI_API_KEY`, so an OpenAI key is never sent to another vendor. Override these hooks where the vendor differs from the spec:

| Hook                                             | Default                                         | Override to                                                                      |
| ------------------------------------------------ | ----------------------------------------------- | -------------------------------------------------------------------------------- |
| `reasoning_params(reasoning)`                    | `{ reasoning_effort: reasoning }`               | send the `reasoning` option in the vendor's own fields (OpenRouter: `reasoning`) |
| `user_id_params(user_id)`                        | `{}`: the `user_id` tag goes in `metadata` only | also send it in a vendor field (OpenRouter: `user`)                              |
| `reasoning_format`                               | `nil`: reasoning is captured, never replayed    | name the vendor's reasoning, so it's replayed                                    |
| `extract_reasoning(response, request:)`          | reads plain-text reasoning                      | return the reasoning parts a response carries                                    |
| `accumulate_reasoning_delta(delta, accumulated)` | reads plain-text reasoning                      | fold a stream delta's reasoning into `accumulated`; return its text fragments    |
| `streamed_reasoning(accumulated)`                | returns the plain-text reasoning                | return the reasoning parts accumulated over a stream                             |
| `reasoning_replay_params(reasoning)`             | replays plain-text reasoning                    | add a replayed assistant message's reasoning in the vendor's fields              |
| `native_finish_reason(choice)`                   | `nil`                                           | return the upstream finish reason a vendor reports beside the normalized one     |

A stream that ends with neither a `finish_reason` nor the `[DONE]` sentinel raises [`Riffer::IncompleteStreamError`](../STREAM_EVENTS.md#incomplete-streams).

The spec has no reasoning field, but many vendors return reasoning as plain text in `reasoning_content` or `reasoning`. The base reads whichever one is there, from responses and streams, into `:text` [reasoning parts](../MESSAGES.md#reasoning).

Some vendors want that reasoning back on later requests, and some reject a tool-calling conversation without it. Define `reasoning_format` to replay it: each part goes back unchanged, in the field it came from. The name must be unique to the vendor, because it tags the parts the provider captures and only parts carrying it are replayed. Without it, reasoning is kept for display and never sent back.

For a vendor that returns reasoning any other way, override the four hooks below `reasoning_format` in the table. They receive the parsed JSON, Hashes with Symbol keys, so a vendor's own fields are there to read:

```ruby
def extract_reasoning(response, request:)
  text = response.dig(:choices, 0, :message, :thoughts)
  text ? [Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: text)] : []
end
```

## Unsupported Options

A vendor with a compatible API rarely takes every option the API defines. On any of the three compatible bases, override the private `unsupported_options` to list the [model options](../AGENTS.md#model_options) your vendor doesn't support:

```ruby
class AcmeChat < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  private

  def unsupported_options = %i[metadata stream_options structured_output seed]
end
```

- **Fields riffer adds itself are left out.** These are `metadata` on every base, which riffer fills from [tags](#tags), `stream_options` on Chat Completions and `include` on Responses. Tags still go on spans. Without `stream_options`, a stream reports token usage only if the vendor sends it unasked.
- **An option the caller passes raises `Riffer::ArgumentError`** before the request is sent, e.g. `AcmeChat does not support seed`. That includes `metadata` or `stream_options` set in `model_options`. `nil` and `[]` don't count as passing it.

The list can hold any field a caller can set in `model_options`, such as `seed` or `reasoning_effort`. It can also hold the options below, which riffer turns into the vendor's fields. List those by the name here: `structured_output`, not the `response_format` it's sent as.

| Option              | Asked for by                                                                                                                                                                               |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `structured_output` | an agent's [`structured_output`](../AGENTS.md#structured_output) with the `:native` strategy. The experimental [`:prompted` strategy](../AGENTS.md#structured-output-strategy-experimental) isn't rejected, but nothing makes the model follow the schema |
| `tools`             | an agent with tools, skills, or deferred tools using the gateway                                                                                                                           |
| `deferred_tools`    | deferred tools with the `:native` strategy; the error suggests `:gateway`. Only needed on `MessagesAPI`, since the OpenAI-compatible bases reject them unless the vendor supports them     |
| `web_search`        | the `web_search` option. Not needed on `ResponsesAPI`, which rejects it unless you override `web_search_tool`                                                                              |
| `reasoning`         | the `reasoning` option on the OpenAI-compatible bases, and an agent's [reasoning level](#reasoning-level) there                                                                            |

On Chat Completions, a caller can ask for reasoning with `reasoning` or by setting `reasoning_effort` directly. If your vendor supports neither, list both: `%i[reasoning reasoning_effort]`.

On `MessagesAPI`, a reasoning level turns into the `thinking` and `output_config` options, so list those instead of `reasoning`.

For a vendor that doesn't take files, or only some types, override the public `file_delivery(file)` to return `:unsupported` for them, which raises `Riffer::FileUnsupportedError`. Call `super` for the rest.

## Streaming Request Bodies (experimental)

With [`stream_request_bodies`](../CONFIGURATION.md#streaming-request-bodies-experimental) on, the OpenAI-compatible bases put an object that responds to `to_s` and `to_json`, not a String, in the `file_data` and `image_url` params of a file sent as base64. Call `to_s` if your `request_body` or client needs the String.

Clients built on `Riffer::HTTP::Client` stream large strings with no changes of their own.

## Overriding the Compatible Bases

The request and response hooks of the three compatible bases are [public API](../STABILITY.md#public-api): override them, and they change only through deprecation. They are:

- `AnthropicCompatible::MessagesAPI`: `messages_path` and `request_body`.
- `OpenAICompatible::ResponsesAPI`: `responses_path`, `request_body`, `reasoning_format` and the hooks in [its table](#responses-api).
- `OpenAICompatible::ChatCompletionsAPI`: `chat_completions_path`, `request_body` and the hooks in [its table](#chat-completions-api).

[`unsupported_options` and `file_delivery`](#unsupported-options) work on all three. The hooks every provider has, documented on the rest of this page, apply as well, such as [`extract_provider_metadata`](#provider-metadata), [`provider_metadata_from_headers`](#from-response-headers) and [`default_reasoning_options`](#reasoning-level). Everything else in a base is internal, even though a subclass can reach it.

## Tool Support

Tools are converted in `build_request_params` and passed through to both `execute_generate` and `execute_stream`:

```ruby
def build_request_params(request)
  tools = request.options[:tools]

  params = {
    model: request.model,
    messages: convert_messages(request.messages)
  }

  if tools && !tools.empty?
    params[:tools] = tools.map { |t| convert_tool(t) }
  end

  params
end

def convert_tool(tool)
  {
    name: tool.name,
    description: tool.description,
    parameters: tool.parameters_schema
  }
end
```

### Deferred tools (experimental)

With an agent's default `:native` [strategy](../AGENTS.md#deferred-tools-strategy-experimental), `build_request_params` receives `options[:deferred_tools]`, every one of the agent's [deferred tools](../AGENTS.md#deferred_tools-experimental) whether loaded or not, next to `options[:tools]`. A provider whose API loads tools on demand sends them that way and works out what each tool result loaded from the names in its `loaded_tools`. A provider without native loading calls `reject_native_deferred_tools!(options)` first, which raises `Riffer::ArgumentError` pointing the caller at `strategy: :gateway` when the request carries deferred tools. Either way, keep `:deferred_tools` out of anything you splat into your SDK request.

```ruby
def build_request_params(request)
  reject_native_deferred_tools!(request.options)

  {
    model: request.model,
    messages: convert_messages(request.messages),
    tools: (request.options[:tools] || []).map { |t| convert_tool(t) },
    **request.options.except(:tools, :deferred_tools)
  }
end
```

An agent with `strategy: :gateway` works on your provider either way, through the [gateway](../TOOLS.md#the-gateway-strategy), with no code in your provider. It never sees `options[:deferred_tools]`. Instead, `build_request_params` receives:

- `options[:tools]` with `Riffer::Providers::DeferredToolGateway::Tool` on the end, on every request of an agent with deferred tools, and on every request whose history has gone through the gateway. It's an ordinary `Riffer::Tool` named `riffer_gateway`, so your tool conversion handles it, strict mode included.
- Messages where each call to a tool that an earlier result loaded, or that was refused as not loaded, is a call to the gateway, its result is named after the gateway, and a result that loaded tools has their descriptions, as they were when they loaded, appended to its content.

The model's calls to the gateway that you return from `extract_tool_calls`, or stream as `ToolCallDone` events, are turned back into calls to the real tools before they leave the provider, and the `ToolCallDelta` events you stream for them are dropped.

This hook is experimental too: `options[:deferred_tools]` and `reject_native_deferred_tools!` can change or be replaced in any minor release (see [Stability](../STABILITY.md#experimental-features)).

## Stream Events

Use the appropriate stream event classes in `execute_stream`:

```ruby
# Text streaming
Riffer::StreamEvents::TextDelta.new("chunk of text")
Riffer::StreamEvents::TextDone.new("complete text")

# Tool calls
Riffer::StreamEvents::ToolCallDelta.new(
  item_id: "id",
  name: "tool_name",
  arguments_delta: '{"partial":'
)
Riffer::StreamEvents::ToolCallDone.new(
  item_id: "id",
  call_id: "call_id",
  name: "tool_name",
  arguments: '{"complete":"args"}'
)

# Reasoning (if supported); see the Reasoning section for building the part
Riffer::StreamEvents::ReasoningDelta.new("thinking...")
Riffer::StreamEvents::ReasoningDone.new(part)

# Server tool blocks (if supported); see the Ordered Parts section
Riffer::StreamEvents::ServerToolDone.new(server_tool_part)

# Web search (if supported)
Riffer::StreamEvents::WebSearchStatus.new("searching", query: "search query")
Riffer::StreamEvents::WebSearchDone.new(
  "search query",
  sources: [{title: "Result", url: "https://example.com"}]
)

# Token usage (emit at end of stream)
Riffer::StreamEvents::TokenUsageDone.new(
  token_usage: Riffer::Providers::TokenUsage.new(
    input_tokens: 100,
    output_tokens: 50
  )
)

# Finish reason (emit at end of stream)
Riffer::StreamEvents::FinishReasonDone.new(
  finish_reason: :stop,
  raw_finish_reason: "done",
  model: "my-model-2026-03-17" # optional: the model the provider reported
)

# Provider metadata (optional; or call yield_provider_metadata, see Provider Metadata below)
Riffer::StreamEvents::ProviderMetadataDone.new(provider_metadata: {"upstream" => "us-east-1"})
```

## Token Usage Semantics

`Riffer::Providers::TokenUsage` is a normalized contract — map your provider's raw usage into the bucket meanings defined in [Messages — Token Usage Semantics](../MESSAGES.md#token-usage-semantics) rather than passing fields through untouched.

## Finish Reasons

`Riffer::Providers::FinishReason` is the same kind of normalized contract — map your provider's raw finish/stop value into the vocabulary defined in [Messages — Finish Reasons](../MESSAGES.md#finish-reasons) (`:stop`, `:length`, `:tool_calls`, `:content_filter`, `:context_window`, `:malformed_output`, `:error`, `:other`), keeping the raw wire value alongside:

```ruby
def extract_finish_reason(response, request:)
  raw = response.stop_reason
  return nil unless raw

  Riffer::Providers::FinishReason.new(
    reason: {"done" => :stop, "max_len" => :length}.fetch(raw, :other),
    raw: raw
  )
end
```

The hook is optional — the base class defaults to `nil` (no finish reason reported). Map unmapped values to `:other`, never raise on a novel wire value.

For streaming, emit a `FinishReasonDone` event near the end of `execute_stream`:

```ruby
yielder << Riffer::StreamEvents::FinishReasonDone.new(finish_reason: :stop, raw_finish_reason: "done")
```

Also have `execute_stream` raise `Riffer::IncompleteStreamError` when the stream ends without the provider's terminal event, rather than returning normally. Otherwise a connection that drops mid-response looks identical to a finished one, and the agent loop accepts a truncated message as complete.

## Provider Metadata

`extract_provider_metadata` is the optional hook for [provider metadata](../MESSAGES.md#provider-metadata): string pairs your adapter knows about a response that riffer has no field for, such as which upstream service answered. It receives the response, the params `build_request_params` returned and [the request](#the-request), so the value can come from any of them. Riffer puts the result on the assistant message, saves it with the history and never sends it to a model API. The base class returns `{}`.

```ruby
def extract_provider_metadata(response, params, request:)
  {"upstream" => response.headers["x-upstream"]}.compact
end
```

A stream has no single response to read it from, so riffer doesn't call `extract_provider_metadata` when streaming. Call `yield_provider_metadata` from `execute_stream` instead. It emits a `ProviderMetadataDone` event, which the agent loop puts on the streamed message, and emits nothing for an empty hash.

For example, a subclass of a built-in adapter that picks the upstream from the request can report it on both paths, letting the parent do the rest. `upstream_for` stands for your own code:

```ruby
class ProxiedAnthropic < Riffer::Providers::Anthropic
  private

  def extract_provider_metadata(_response, params, request:)
    {"upstream" => upstream_for(params)}
  end

  def execute_stream(params, yielder, request:)
    super
    yield_provider_metadata(yielder, {"upstream" => upstream_for(params)})
  end
end
```

The value comes back with the history, so an adapter can keep a session on the same upstream by reading it in `build_request_params`:

```ruby
def build_request_params(request)
  last = request.messages.grep(Riffer::Messages::Assistant).last
  upstream = last.provider_metadata["upstream"] if last
  # ...
end
```

### From Response Headers

`provider_metadata_from_headers` is the optional hook for values a response reports in its HTTP headers, such as which upstream a gateway used. The base class returns `{}`.

```ruby
class ProxiedAnthropic < Riffer::Providers::Anthropic
  private

  def provider_metadata_from_headers(headers, request:)
    {"upstream" => headers["x-upstream"]}.compact
  end
end
```

It runs once for each HTTP response, and header lookups are case-insensitive. After retries, only the response that is used counts. A paused Anthropic turn takes several responses, and a later value wins on a shared key.

| Call                                    | Where the value goes                                                              |
| --------------------------------------- | --------------------------------------------------------------------------------- |
| `generate_text` succeeds                | The message's `provider_metadata`                                                 |
| `stream_text` succeeds                  | A `ProviderMetadataDone` event, emitted before any other event from that response |
| `stream_text` gets a non-success status | The same event, then `Riffer::APIError` is raised                                 |
| A stream fails partway                  | The same event, emitted before the failure                                        |
| `generate_text` fails                   | Nowhere, as there is no message. Read [`APIError#headers`][errors] instead.       |

When the hook and `extract_provider_metadata` return the same key, `extract_provider_metadata` wins. The hook doesn't run if a stream's connection drops before the first byte of the body arrives. What it returns is saved with the history, so don't return sensitive headers.

Every built-in provider that calls a model API supports the hook, except [Amazon Bedrock](AMAZON_BEDROCK.md#response-headers). If you replaced Riffer's HTTP client, see [Your own HTTP client](#your-own-http-client).

In a provider you write from `Riffer::Providers::Base`, `execute_generate` and `execute_stream` receive a block. Call it with each response's headers, before yielding any stream event:

```ruby
def execute_generate(params, request:)
  response = client.generate(**params)
  yield response.headers
  response
end
```

#### Your own HTTP client

The HTTP client is what receives the headers, so a client you write has to pass them on. Riffer gives it a callable as `on_response_headers:`. Call it once per request with the response headers, before yielding the first chunk and before raising `Riffer::APIError`. A client that wraps one of Riffer's only has to forward it:

```ruby
class InstrumentedClient
  def initialize(client)
    @client = client
  end

  def post(path, body, on_response_headers: nil)
    @client.post(path, body, on_response_headers: on_response_headers)
  end

  def post_stream(path, body, on_response_headers: nil, &block)
    @client.post_stream(path, body, on_response_headers: on_response_headers, &block)
  end
end
```

Write the keyword out in both methods, as above. Riffer passes it only to a method that names it, so one that takes `...` or `**options`, or a `SimpleDelegator`, still works but the hook doesn't run.

[errors]: ../CONFIGURATION.md#errors

## Response Model

`extract_model` is the optional hook for the id your provider reports for the [model that answered](../MESSAGES.md#response-model). Read it from the response:

```ruby
def extract_model(response, request:)
  response.model
end
```

The base class defaults to `nil`, and the requested model stands in for one the provider doesn't report. For streaming, pass it to `yield_finish_reason(yielder, finish_reason, model: ...)` near the end of `execute_stream`, which puts it on the `FinishReasonDone` event; when the event carries none, the agent loop uses the requested model.

## Reasoning

`extract_reasoning` is the optional hook for reasoning models — return the response's thinking blocks as [`Riffer::Messages::Assistant::ReasoningPart`s](../MESSAGES.md#reasoning) and the base class attaches them to the assistant message, where your application can persist them and hand them back on the next turn:

```ruby
def extract_reasoning(response, request:)
  response.thinking_blocks.map do |block|
    Riffer::Messages::Assistant::ReasoningPart.new(
      type: :encrypted,
      data: block.data,
      signature: block.signature,
      format: "my-provider-v1"
    )
  end
end
```

The base class defaults to `[]`, so a provider without reasoning stays valid.

Your adapter owns its `format` string: pick one value per wire shape, replay only the parts carrying a value you recognize, and skip the rest — history that travelled through another provider must never make a request fail. Never reorder or edit a part; the provider's signature covers its exact bytes.

For streaming, emit one `ReasoningDone` per block, carrying the part so the agent loop can accumulate it:

```ruby
part = Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: "complete reasoning", format: "my-provider-v1")

yielder << Riffer::StreamEvents::ReasoningDelta.new("thinking...")
yielder << Riffer::StreamEvents::ReasoningDone.new(part)
```

If your adapter surfaces reasoning text but cannot yet replay it, call `yield_reasoning_done(yielder, text)` instead. It wraps the text in a `:text` part with no `format`, which persists for display and is skipped on replay.

## Ordered Parts

By default the base class builds the assistant message's [parts](../MESSAGES.md#parts) from `extract_reasoning`, `extract_content` and `extract_tool_calls`, in that order. If your provider interleaves blocks in one turn and needs them back in that order, override `extract_parts` instead and return every block as a part, in response order:

```ruby
def extract_parts(response, request:)
  response.blocks.filter_map do |block|
    case block.type
    when "text" then Riffer::Messages::Assistant::TextPart.new(block.text)
    when "thinking" then Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: block.text, signature: block.signature, format: "my-provider-v1")
    when "tool_call" then Riffer::Messages::Assistant::ToolCall.new(call_id: block.id, name: block.name, arguments: block.arguments)
    when "search" then Riffer::Messages::Assistant::ServerToolPart.new(name: "web_search", kind: :call, id: block.id, data: block.to_json, format: "my-provider-v1")
    end
  end
end
```

Then replay by walking `message.parts` rather than reading `content`, `tool_calls` and `reasoning` separately, and skip parts whose `format` you don't recognize.

For streaming, emit `ServerToolDone` for each server tool block, and keep text deltas, `ReasoningDone` and `ToolCallDone` in the order the blocks arrive. The agent loop builds the parts in that order.

## Reasoning Level

When an agent sets [`reasoning`](../AGENTS.md#reasoning), riffer resolves the level to `model_options` params before calling `build_request_params`, so your provider receives ordinary options and never sees the level itself. It uses the model's [catalog](../CATALOG.md#reasoning) entry under your registration key first, then your provider's default. Override the private `default_reasoning_options` to supply one:

```ruby
private

def default_reasoning_options(level)
  { reasoning_effort: level.to_s }
end
```

The base class returns `nil`, which makes riffer raise `Riffer::ArgumentError` for any level the catalog doesn't map.

## Tags

Every agent call passes a `:tags` option: a flat `String => String` hash of the caller's [per-call tags](../AGENTS.md#per-call-tags) plus the [default tags](../AGENTS.md#default-tags). `kind` (`"agent"`, or `"judge"` for [evals](../EVALS.md) judge calls) and `agent` (the agent or evaluator identifier) tell you who the call is on behalf of:

```ruby
def build_request_params(request)
  tags = request.options[:tags] || {}

  {
    agent: tags["agent"],
    user: tags["user_id"],
    messages: convert_messages(request.messages),
    model: request.model,
    **request.options.except(:tools, :tags),
  }
end
```

Map tags to your service's native request field, or drop them, but don't pass `:tags` on to an SDK verbatim.

## Trace Provider Name

LLM-call and agent-run spans stamp `gen_ai.provider.name` from the `semconv_provider_name` class method. The default is your snake_cased class name; override it when a [GenAI semconv well-known value](https://opentelemetry.io/docs/specs/semconv/gen-ai/) exists for your provider:

```ruby
def self.semconv_provider_name
  "my_provider"
end
```

## Error Handling

Turn your SDK's errors into Riffer errors, so callers rescue the same classes whatever the provider. An API failure becomes a `Riffer::APIError` carrying the HTTP status and body, like the built-in providers raise. `headers:` is optional and takes the response's headers:

```ruby
def execute_generate(params, request:)
  client.generate(**params)
rescue MyProviderGem::APIError => e
  raise Riffer::APIError.new("MyProvider API error (#{e.status}): #{e.message}", status: e.status, body: e.body)
end
```

Raise `Riffer::ArgumentError` for a request your provider can't send, such as an option it doesn't support.

## Complete Example

```ruby
# lib/riffer/providers/my_provider.rb

class Riffer::Providers::MyProvider < Riffer::Providers::Base
  def initialize(client: nil, catalog: nil)
    super
    depends_on "my_provider_gem"
  end

  private

  # Hook methods

  def build_client
    ::MyProviderGem::Client.new(api_key: ENV["MY_PROVIDER_API_KEY"])
  end

  def build_request_params(request)
    system_message = extract_system(request.messages)
    conversation = request.messages.reject { |m| m.is_a?(Riffer::Messages::System) }
    tools = request.options[:tools]

    params = {
      model: request.model,
      messages: convert_messages(conversation),
      system: system_message,
      max_tokens: request.options[:max_tokens] || 4096,
      **request.options.except(:tools, :max_tokens, :tags)
    }

    if tools && !tools.empty?
      params[:tools] = tools.map { |t| convert_tool(t) }
    end

    params
  end

  def execute_generate(params, request:)
    client.create(**params)
  end

  def execute_stream(params, yielder, request:)
    accumulated_text = ""

    client.stream(**params) do |event|
      case event.type
      when :text_delta
        accumulated_text += event.text
        yielder << Riffer::StreamEvents::TextDelta.new(event.text)
      when :message_stop
        yielder << Riffer::StreamEvents::TextDone.new(accumulated_text)
      when :usage
        yielder << Riffer::StreamEvents::TokenUsageDone.new(
          token_usage: Riffer::Providers::TokenUsage.new(
            input_tokens: event.usage.input_tokens,
            output_tokens: event.usage.output_tokens
          )
        )
      end
    end
  end

  def extract_token_usage(response, request:)
    usage = response.usage
    return nil unless usage

    Riffer::Providers::TokenUsage.new(
      input_tokens: usage.input_tokens,
      output_tokens: usage.output_tokens
    )
  end

  def extract_content(response, request:)
    response.content.select { |block| block.type == "text" }.map(&:text).join
  end

  def extract_tool_calls(response, request:)
    response.content.select { |block| block.type == "tool_use" }.map do |block|
      Riffer::Messages::Assistant::ToolCall.new(
        call_id: block.id,
        name: block.name,
        arguments: block.input.to_json
      )
    end
  end

  # Helper methods

  def extract_system(messages)
    system_msg = messages.find { |m| m.is_a?(Riffer::Messages::System) }
    system_msg&.content
  end

  def convert_messages(messages)
    messages.map do |msg|
      case msg
      when Riffer::Messages::User
        {role: "user", content: msg.content}
      when Riffer::Messages::Assistant
        {role: "assistant", content: msg.content}
      when Riffer::Messages::Tool
        {role: "user", content: [{type: "tool_result", tool_use_id: msg.tool_call_id, content: msg.content}]}
      end
    end
  end

  def convert_tool(tool)
    {
      name: tool.name,
      description: tool.description,
      input_schema: tool.parameters_schema
    }
  end
end
```
