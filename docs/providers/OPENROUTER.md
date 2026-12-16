# OpenRouter Provider

The OpenRouter provider connects Riffer to [OpenRouter](https://openrouter.ai) — a unified gateway that exposes hundreds of LLMs from many vendors (Anthropic, OpenAI, Meta, Mistral, DeepSeek, Google, Grok, Qwen, and more) behind a single OpenAI-compatible Chat Completions endpoint.

OpenRouter is useful when you want one credential, one model-string format, and access to models Riffer doesn't have a direct provider for. It also offers built-in routing, fallback, and prompt transforms.

> **Note:** OpenRouter exposes only the OpenAI **Chat Completions** API, not the Responses API. That's why this provider does not subclass `Riffer::Providers::OpenAI` (which uses Responses). It builds on `Riffer::Providers::OpenAICompatible::ChatCompletionsAPI`, the base for Chat Completions vendors.

## Installation

Turn on the `openrouter_http_client` [future flag](../CONFIGURATION.md#future-flags) to send requests through riffer's own [HTTP client](#http-client), which needs no extra gem:

```ruby
Riffer.configure do |config|
  config.future.openrouter_http_client = true
end
```

Without the flag, the provider uses the deprecated [openai gem](#the-openai-gem-deprecated).

## Configuration

Set your API key globally:

```ruby
Riffer.configure do |config|
  config.openrouter.api_key = ENV['OPENROUTER_API_KEY']
end
```

The `api_key` resolves in order: `Riffer.config.openrouter.api_key` → `ENV['OPENROUTER_API_KEY']`.

## HTTP Client

Riffer can send OpenRouter requests through its own HTTP client instead of the openai gem: the [OpenAI client](OPENAI.md#http-client), `Riffer::Providers::OpenAI::Client`, pointed at OpenRouter's API. The `openrouter_http_client` flag (see [Installation](#installation)) turns it on. See [UPGRADING.md](https://github.com/janeapp/riffer/blob/main/UPGRADING.md) for what changes.

With the flag on, the provider builds a client from the configured credentials. When `config.openrouter.api_key` is unset it reads `OPENROUTER_API_KEY`, and with neither set it raises `Riffer::ArgumentError`. No `OPENAI_*` variables are read; custom headers go in the client's `headers:`.

To change timeouts, add retries or go through a proxy, build your own client and assign it to `config.openrouter.client`. A riffer client you assign is used with or without the flag:

```ruby
Riffer.configure do |config|
  config.openrouter.client = Riffer::Providers::OpenAI::Client.new(
    api_key: ENV['OPENROUTER_API_KEY'],
    base_url: Riffer::Providers::OpenRouter::BASE_URL,
    label: 'OpenRouter',
    connection: Faraday.new(request: { open_timeout: 10, read_timeout: 120 })
  )
end
```

The setting accepts a client instance or a no-argument `Proc`, resolved on every LLM call — see [Configuration → Provider Clients](../CONFIGURATION.md#provider-clients).

| Option       | Default                                | Description                                                                                                                                  |
| ------------ | -------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| `api_key`    | required                               | Sent as `Authorization: Bearer <api_key>`                                                                                                    |
| `base_url`   | `https://api.openai.com/v1`            | API root; set it to `Riffer::Providers::OpenRouter::BASE_URL` (`https://openrouter.ai/api/v1`). Requests go to `<base_url>/chat/completions` |
| `label`      | `OpenAI`                               | Names the vendor in API error messages; set it to `OpenRouter`                                                                               |
| `headers`    | `{}`                                   | Sent on every request; replaces riffer's headers of the same name                                                                            |
| `connection` | Faraday defaults, 10s open / 600s read | Your own `Faraday::Connection`; see [Connections][connections]                                                                               |

Timeouts, retries, proxies and errors are covered in [Configuration → Connections][connections]. An API error becomes a `Riffer::APIError` carrying the HTTP status and body, e.g. `OpenRouter API error (401): No cookie auth credentials found` with `label: 'OpenRouter'`, and an error chunk mid-stream raises one with the chunk as its body. No requests are retried unless your connection adds retries.

With the flag on, an `OpenAI::Client` from the openai gem is not accepted and raises `Riffer::ArgumentError`.

[connections]: ../CONFIGURATION.md#connections

## Supported Models

Use any OpenRouter model in the `openrouter/<openrouter-model-id>` format. The OpenRouter model ID is everything after the first slash:

```ruby
model 'openrouter/anthropic/claude-sonnet-4.6'
model 'openrouter/openai/gpt-4o-mini'
model 'openrouter/meta-llama/llama-3.1-70b-instruct'
model 'openrouter/deepseek/deepseek-r1'
model 'openrouter/mistralai/mixtral-8x22b-instruct'
```

See OpenRouter's [model catalog](https://openrouter.ai/models) for the full list.

## Model Options

### temperature, max_tokens, top_p, etc.

Standard sampling options pass through to the underlying model:

```ruby
model_options temperature: 0.5, max_tokens: 2048
```

### reasoning

For reasoning models (DeepSeek R1, OpenAI o-series via OpenRouter, etc.):

```ruby
model_options reasoning: 'high'  # 'low' | 'medium' | 'high'
```

Pass a hash for finer control:

```ruby
model_options reasoning: {effort: 'medium', max_tokens: 5000}
```

Streaming yields `Riffer::StreamEvents::ReasoningDelta` and `ReasoningDone` events when the model returns reasoning content.

The agent-level [`reasoning`](../AGENTS.md#reasoning) setting writes this same option by default: `reasoning :low` sends `reasoning: 'low'`, and `:off` sends `'none'`. A [catalog](../CATALOG.md#reasoning) entry can map a level differently.

### provider (routing preferences)

Pin which upstream provider OpenRouter should use, set allow/deny lists, or prefer a sort order:

```ruby
model_options provider: {
  order: ['anthropic', 'openai'],
  allow_fallbacks: false
}
```

See OpenRouter's [provider routing docs](https://openrouter.ai/docs/provider-routing) for the full schema.

### models (fallback chain)

If the primary model is unavailable, OpenRouter will try the next one in the list:

```ruby
model_options models: ['openai/gpt-4o', 'anthropic/claude-sonnet-4.6']
```

### transforms

Prompt transforms applied by OpenRouter (e.g. middle-out auto-truncation):

```ruby
model_options transforms: ['middle-out']
```

## Example

```ruby
Riffer.configure do |config|
  config.openrouter.api_key = ENV['OPENROUTER_API_KEY']
end

class TranslateAgent < Riffer::Agent
  model 'openrouter/anthropic/claude-sonnet-4.6'
  instructions 'You translate English to French.'
end

puts TranslateAgent.new.generate('Hello, world!')
```

## Streaming

```ruby
agent.stream('Explain Ruby blocks').each do |event|
  case event
  when Riffer::StreamEvents::TextDelta
    print event.content
  when Riffer::StreamEvents::ReasoningDelta
    print "[thinking] #{event.content}"
  when Riffer::StreamEvents::TokenUsageDone
    puts "\n[tokens: #{event.token_usage.total_tokens}]"
  end
end
```

The provider opts into `stream_options: {include_usage: true}` automatically so `TokenUsageDone` fires reliably.

## Tool Calling

Tools are converted to OpenAI Chat Completions function format. The provider handles tool name encoding/decoding (slashes in tool names are wire-encoded with `__`) just like the OpenAI and Anthropic providers.

```ruby
class CalculatorTool < Riffer::Tool
  description 'Performs basic math'
  params do
    required :operation, :string, enum: ['add', 'subtract', 'multiply', 'divide']
    required :a, :number
    required :b, :number
  end

  def call(context:, operation:, a:, b:)
    result = case operation
    when 'add' then a + b
    when 'subtract' then a - b
    when 'multiply' then a * b
    when 'divide' then a / b
    end
    text(result.to_s)
  end
end

class MathAgent < Riffer::Agent
  model 'openrouter/openai/gpt-4o-mini'
  uses_tools [CalculatorTool]
end
```

## Deferred Tools (experimental)

OpenRouter has no native deferred loading, so an agent with [deferred tools](../AGENTS.md#deferred_tools-experimental) on OpenRouter needs the [gateway strategy](../AGENTS.md#deferred-tools-strategy-experimental), `deferred_tools [...], strategy: :gateway`; without it, each `generate` or `stream` raises `Riffer::ArgumentError` before sending a request. Every request then has one extra function in `tools`, the [gateway](../TOOLS.md#the-gateway-strategy), and the model calls a loaded tool through it, so `tools` stays the same and a load keeps the prompt cache. Calls come back under the real tool's name.

The gateway is sent with `strict: true`, like every other tool. Its parameters are two required strings, `name` and `arguments` (the loaded tool's arguments, JSON-encoded), with no additional properties, so the schema is valid in strict mode; riffer checks the arguments against the real tool's `params` when it runs.

The tool list holding steady keeps the cache valid, but whether the next request reads it is up to OpenRouter's routing. A model served by several upstreams can have its requests spread across them, and they share no cache, so the turn after a load may miss. Pin one upstream with [`provider`](#provider-routing-preferences) (`provider: {order: ['coreweave'], allow_fallbacks: false}`) when cache hits matter.

## Reasoning Models

Reasoning models surface their thought process via OpenRouter's normalised `reasoning_details` field. Enable it with the `reasoning` option:

```ruby
class ThinkAgent < Riffer::Agent
  model 'openrouter/deepseek/deepseek-r1'
  model_options reasoning: 'medium'
end

ThinkAgent.new.stream('What is 2+2? Think step by step.').each do |event|
  case event
  when Riffer::StreamEvents::ReasoningDelta
    print "[reasoning] #{event.content}"
  when Riffer::StreamEvents::TextDelta
    print event.content
  end
end
```

### Reasoning Replay

Each entry in OpenRouter's `reasoning_details` becomes a [`ReasoningPart`](../MESSAGES.md#reasoning) on the assistant message, on both `generate_text` and `stream_text`, with nothing dropped:

| `reasoning_details` field | `ReasoningPart` field                                                                                         |
| ------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `type`                    | `type`: `reasoning.text` → `:text`, `reasoning.summary` → `:summary`, `reasoning.encrypted` → `:encrypted` |
| `text` / `summary`        | `text`                                                                                                        |
| `data`                    | `data`                                                                                                        |
| `signature`               | `signature`                                                                                                   |
| `id`                      | `id`                                                                                                          |
| `format`                  | `format` (e.g. `"anthropic-claude-v1"`, `"openai-responses-v1"`, `"unknown"`)                                 |

When streaming, OpenRouter splits one block into many fragments that share an `index`. The provider concatenates their `text`, `summary`, and `data` and keeps the `signature`, `id`, and `format` that arrive along the way, so each block ends as one `ReasoningDone` part. Each non-empty `text` or `summary` fragment is also yielded as a `ReasoningDelta`. Detail types riffer doesn't know are skipped.

On the next request, the assistant message's parts go back as `reasoning_details` in their original order and unchanged. This is what lets Anthropic and Gemini models continue signed thinking across a tool-call loop, and lets OpenAI models reuse their encrypted reasoning. Following the [replay contract](../MESSAGES.md#reasoning), only parts whose `format` is one OpenRouter documents are sent: `unknown`, `openai-responses-v1`, `azure-openai-responses-v1`, `bedrock-openai-responses-v1`, `bedrock-xai-responses-v1`, `xai-responses-v1`, `meta-responses-v1`, `anthropic-claude-v1`, and `google-gemini-v1` (listed in `Riffer::Providers::OpenRouter::REASONING_FORMATS`). Parts with no `format`, or one produced by another adapter such as `mock-v1`, are skipped. The `index` is not stored, since the parts' order already carries it.

## Routing & Fallbacks

Survive an upstream outage by chaining models:

```ruby
class ResilientAgent < Riffer::Agent
  model 'openrouter/openai/gpt-4o-mini'
  model_options models: [
    'openai/gpt-4o-mini',
    'anthropic/claude-haiku-4.5',
    'google/gemini-flash-1.5'
  ]
end
```

Pin to a specific upstream when consistency matters:

```ruby
model_options provider: {order: ['anthropic'], allow_fallbacks: false}
```

## Message Format

Riffer messages convert to Chat Completions roles:

| Riffer Message | Chat Completions Role |
| -------------- | --------------------- |
| `System`       | `system`              |
| `User`         | `user`                |
| `Assistant`    | `assistant`           |
| `Tool`         | `tool`                |

User messages with files become multi-part content (`image_url` for images, `file` for documents). A document without a `filename` is sent as `file` plus its type's extension (`file.pdf`, `file.txt`). Assistant tool calls go into a nested `tool_calls` array on the assistant message.

## Limitations (v1)

- **No unified web search.** OpenRouter doesn't expose a cross-vendor web-search tool — capability varies per upstream model.
- **Audio and image generation models** are not supported.
- **Responses API features** (e.g. OpenAI's `response.id` for continuation) are unavailable — OpenRouter implements only Chat Completions.

## Direct Provider Usage

```ruby
provider = Riffer::Providers::OpenRouter.new

response = provider.generate_text(
  prompt: 'Hello!',
  model: 'anthropic/claude-sonnet-4.6',
  temperature: 0.7
)

puts response.content
puts response.token_usage.total_tokens
```

## The openai gem (deprecated)

Without `config.future.openrouter_http_client`, the provider sends requests through the openai gem and reports the `openrouter_gem_client` deprecation. A later breaking release removes this path; see [Providers → The openai gem](PROVIDERS.md#the-openai-gem-deprecated). Until then, the path needs the gem in your Gemfile:

```ruby
gem 'openai'
```

On the gem, anything beyond the API key (timeouts, retries, proxies) is set on your own `OpenAI::Client` pinned to the OpenRouter endpoint:

```ruby
Riffer.configure do |config|
  config.openrouter.client = OpenAI::Client.new(
    api_key: ENV['OPENROUTER_API_KEY'],
    base_url: 'https://openrouter.ai/api/v1',
    timeout: 60
  )
end
```
