# Providers Overview

Providers are adapters that connect Riffer to LLM services. They implement a common interface for text generation and streaming.

## Available Providers

| Provider              | Identifier         | Tier                 | Gem Required             |
| --------------------- | ------------------ | -------------------- | ------------------------ |
| OpenAI                | `openai`           | Tier 1               | None                     |
| Amazon Bedrock        | `amazon_bedrock`   | Tier 1               | `aws-sdk-bedrockruntime` |
| Anthropic             | `anthropic`        | Tier 1               | None                     |
| Gemini                | `gemini`           | Tier 1               | None                     |
| Google Cloud (Gemini) | `google_cloud`     | Tier 1               | `googleauth`             |
| Google Cloud (Claude) | `anthropic_vertex` | Tier 1               | `googleauth`             |
| OpenRouter            | `openrouter`       | Tier 1               | None                     |
| Alibaba Cloud         | `alibaba`          | Tier 2               | None                     |
| Azure                 | `azure`            | Tier 2               | None                     |
| DeepSeek              | `deepseek`         | Tier 2               | None                     |
| Hugging Face          | `hugging_face`     | Tier 2               | None                     |
| MiniMax               | `minimax`          | Tier 2               | None                     |
| Mistral               | `mistral`          | Tier 2               | None                     |
| Moonshot AI           | `moonshot`         | Tier 2               | None                     |
| Ollama                | `ollama`           | Tier 2               | None                     |
| Vercel AI Gateway     | `vercel`           | Tier 2               | None                     |
| xAI                   | `xai`              | Tier 2               | None                     |
| Z.ai                  | `zai`              | Tier 2               | None                     |
| Mock                  | `mock`             | None, it's for tests | None                     |

## Provider Tiers

A provider's tier tells you how much testing is behind it:

| Tier   | What it means                                                                                   | Providers                                                                                                          |
| ------ | ----------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| Tier 1 | Actively maintained, and tested against the provider's API                                      | `openai`, `anthropic`, `gemini`, `amazon_bedrock`, `openrouter`, `anthropic_vertex`, `google_cloud`                |
| Tier 2 | **Not tested against the vendor's API.** Included because the vendor says its API is compatible | `alibaba`, `azure`, `deepseek`, `hugging_face`, `minimax`, `mistral`, `moonshot`, `ollama`, `vercel`, `xai`, `zai` |
| Tier 3 | Not included in Riffer. You write it yourself                                                   | Your own [custom providers](CUSTOM_PROVIDERS.md)                                                                   |

Try a Tier 2 provider with your own models and features before you rely on it. See [Stability → Provider tiers](../STABILITY.md#provider-tiers) for what each tier promises.

## Tier 2 Providers

Set a provider's settings on `config.<identifier>`, or use its environment variables, and put its identifier in front of the model:

| Provider          | Class         | Settings              | Environment variables                           | API                     | Example model                                  |
| ----------------- | ------------- | --------------------- | ----------------------------------------------- | ----------------------- | ---------------------------------------------- |
| Alibaba Cloud     | `Alibaba`     | `api_key`, `base_url` | `DASHSCOPE_API_KEY`                             | OpenAI Chat Completions | `alibaba/qwen4-max`                            |
| Azure             | `Azure`       | `api_key`, `endpoint` | `AZURE_OPENAI_API_KEY`, `AZURE_OPENAI_ENDPOINT` | OpenAI Responses        | `azure/gpt-5-mini`                             |
| DeepSeek          | `DeepSeek`    | `api_key`, `base_url` | `DEEPSEEK_API_KEY`                              | OpenAI Responses        | `deepseek/deepseek-flash`                      |
| Hugging Face      | `HuggingFace` | `api_key`, `base_url` | `HF_TOKEN`                                      | OpenAI Chat Completions | `hugging_face/deepseek-ai/DeepSeek-V4.1-Flash` |
| MiniMax           | `MiniMax`     | `api_key`, `base_url` | `MINIMAX_API_KEY`                               | OpenAI Chat Completions | `minimax/MiniMax-M4`                           |
| Mistral           | `Mistral`     | `api_key`, `base_url` | `MISTRAL_API_KEY`                               | OpenAI Responses        | `mistral/mistral-5-nano`                       |
| Moonshot AI       | `Moonshot`    | `api_key`, `base_url` | `MOONSHOT_API_KEY`                              | OpenAI Chat Completions | `moonshot/kimi-k3.1-pro`                       |
| Ollama            | `Ollama`      | `api_key`, `base_url` | `OLLAMA_API_KEY`                                | OpenAI Chat Completions | `ollama/gemma4:31b`                            |
| Vercel AI Gateway | `Vercel`      | `api_key`, `base_url` | `AI_GATEWAY_API_KEY`                            | OpenAI Chat Completions | `vercel/anthropic/claude-sonnet-5`             |
| xAI               | `XAI`         | `api_key`, `base_url` | `XAI_API_KEY`                                   | OpenAI Responses        | `xai/grok-4.7`                                 |
| Z.ai              | `ZAI`         | `api_key`, `base_url` | `ZAI_API_KEY`                                   | OpenAI Chat Completions | `zai/glm-5.4`                                  |

The classes are under `Riffer::Providers`, e.g. `Riffer::Providers::Alibaba`. `api_key` is required, and so is `endpoint` on Azure. `base_url` is optional: set it to use another of the vendor's endpoints, such as a regional one.

We built these from the vendors' docs in December 2026, and they don't all support the same features:

| Provider          | Images        | Documents | Structured output | Reasoning replay | Tags                            | Native deferred tools |
| ----------------- | ------------- | --------- | ----------------- | ---------------- | ------------------------------- | --------------------- |
| Alibaba Cloud     | URL or base64 | No        | Yes               | Yes              | Spans only                      | No                    |
| Azure             | URL or base64 | Yes       | Yes               | Yes              | `metadata`, `safety_identifier` | Yes                   |
| DeepSeek          | URL or base64 | No        | Yes               | Yes              | Spans only                      | No                    |
| Hugging Face      | URL or base64 | No        | Yes               | No               | Spans only                      | No                    |
| MiniMax           | URL or base64 | No        | No                | Yes              | Spans only                      | No                    |
| Mistral           | URL or base64 | Yes       | Yes               | Yes              | `metadata`                      | No                    |
| Moonshot AI       | Base64 only   | No        | Yes               | Yes              | Spans only                      | No                    |
| Ollama            | Base64 only   | No        | No                | No               | Spans only                      | No                    |
| Vercel AI Gateway | URL or base64 | Yes       | Yes               | No               | Spans only                      | No                    |
| xAI               | URL or base64 | No        | Yes               | Yes              | Spans only                      | No                    |
| Z.ai              | URL or base64 | Yes       | No                | Yes              | Spans only                      | No                    |

- **Images and documents** a provider doesn't take raise `Riffer::FileUnsupportedError`. For "Base64 only", pass the image's data or [allow downloads](../CONFIGURATION.md#file-downloads).
- **Structured output** means the vendor's native support, and it also depends on the model. "No" raises `Riffer::ArgumentError`.
- **Reasoning replay** is whether the model's reasoning is sent back on later turns.
- **[Tags](../AGENTS.md#per-call-tags)** are always recorded on spans. The table shows the request fields they're also sent in; `safety_identifier` takes the `user_id` tag.
- **[Deferred tools](../AGENTS.md#deferred-tools-strategy-experimental)** work on every provider with `strategy: :gateway`. Without it, "No" raises `Riffer::ArgumentError`.
- **[Reasoning levels](../CATALOG.md#provider-defaults)** depend on the model, and many models can't turn reasoning off.

Some vendors also have quirks of their own:

- **Alibaba Cloud** keys work in one region only. The default endpoint is Singapore.
- **Azure** takes the name of your deployment as the model, and the same [model options](OPENAI.md#model-options) as the OpenAI provider.
- **Ollama** means Ollama's cloud. A local Ollama server is self-hosted, so it's [Tier 3](../STABILITY.md#tier-3).

## Model String Format

Agents specify providers using the `provider/model` format:

```ruby
class MyAgent < Riffer::Agent
  model 'openai/gpt-5-mini'                                           # OpenAI
  model 'amazon_bedrock/us.anthropic.claude-haiku-4-5-20251001-v1:0'  # Bedrock
  model 'anthropic/claude-haiku-4-5-20251001'                         # Anthropic
  model 'gemini/gemini-3.5-flash-lite'                                # Gemini
  model 'google_cloud/gemini-3.5-flash-lite'                          # Google Cloud (Gemini)
  model 'anthropic_vertex/claude-haiku-5-5'                           # Google Cloud (Claude)
  model 'openrouter/anthropic/claude-sonnet-4.6'                      # OpenRouter
  model 'mock/any'                                                    # Mock provider
end
```

Tier 2 providers use the same format. See [Tier 2 Providers](#tier-2-providers) for an example model on each.

## Credentials and Clients

By default, credentials come from configuration, so `Riffer::Providers::OpenAI.new` needs no arguments.

| Provider                              | Configured credentials                                                   |
| ------------------------------------- | ------------------------------------------------------------------------ |
| OpenAI                                | `config.openai.api_key`, `config.openai.base_url`                        |
| Anthropic                             | `config.anthropic.api_key`, `config.anthropic.base_url`                  |
| Amazon Bedrock                        | `config.amazon_bedrock.api_token`, `config.amazon_bedrock.region`        |
| Gemini                                | `config.gemini.api_key`, `config.gemini.base_url`                        |
| Google Cloud (Gemini, Claude)         | `config.google_cloud.project_id`, `.location`, `.credentials`            |
| OpenRouter                            | `config.openrouter.api_key`                                              |
| [Tier 2 providers](#tier-2-providers) | `config.<identifier>`, with the provider's settings from the table above |

Out of the box, each provider builds a client from these credentials. Everything else — timeouts, retries, proxies, custom auth — is configured by assigning your own client (an instance, or a `Proc` resolved on every LLM call) to `Riffer.config.<provider>.client`. See [Configuration → Provider Clients](../CONFIGURATION.md#provider-clients).

To use other credentials for one provider instance, pass them to its constructor, e.g. `Riffer::Providers::OpenAI.new(api_key: key)`. See [Configuration → Provider constructor arguments](../CONFIGURATION.md#provider-constructor-arguments).

## Provider Interface

All providers inherit from `Riffer::Providers::Base` and implement:

### generate_text

Generates a response synchronously:

```ruby
provider = Riffer::Providers::OpenAI.new

response = provider.generate_text(
  prompt: "Hello!",
  model: "gpt-5-mini"
)
# => Riffer::Messages::Assistant

# Or with messages
response = provider.generate_text(
  messages: [Riffer::Messages::User.new("Hello!")],
  model: "gpt-5-mini"
)
```

### stream_text

Streams a response as an Enumerator:

```ruby
provider.stream_text(prompt: "Tell me a story", model: "gpt-5-mini").each do |event|
  case event
  when Riffer::StreamEvents::TextDelta
    print event.content
  end
end
```

## Method Parameters

| Parameter   | Description                                                                 |
| ----------- | --------------------------------------------------------------------------- |
| `prompt`    | String prompt (required if `messages` not provided)                         |
| `system`    | Optional system message string                                              |
| `messages`  | Array of message objects/hashes (alternative to `prompt`)                   |
| `model`     | Model name string                                                           |
| `tools`     | Array of Tool classes                                                       |
| `**options` | Provider-specific options (including `web_search` if supported by provider) |

You must provide either `prompt` or `messages`, but not both.

## Using Providers Directly

While agents abstract provider usage, you can use providers directly:

```ruby
require 'riffer'

Riffer.configure do |config|
  config.openai.api_key = ENV['OPENAI_API_KEY']
end

provider = Riffer::Providers::OpenAI.new

# Simple prompt
response = provider.generate_text(
  prompt: "What is Ruby?",
  model: "gpt-5-mini"
)
puts response.content

# With system message
response = provider.generate_text(
  prompt: "Explain recursion",
  system: "You are a programming tutor. Use simple language.",
  model: "gpt-5-mini"
)

# With message history
messages = [
  Riffer::Messages::System.new("You are helpful."),
  Riffer::Messages::User.new("Hi!"),
  Riffer::Messages::Assistant.new("Hello!"),
  Riffer::Messages::User.new("How are you?")
]

response = provider.generate_text(
  messages: messages,
  model: "gpt-5-mini"
)
```

## Tool Support

Providers convert tools to their native format:

```ruby
class WeatherTool < Riffer::Tool
  description "Gets weather"
  params do
    required :city, :string
  end
  def call(context:, city:)
    text("Sunny in #{city}")
  end
end

response = provider.generate_text(
  prompt: "What's the weather in Tokyo?",
  model: "gpt-5-mini",
  tools: [WeatherTool]
)

if response.tool_calls.any?
  # Handle tool calls
end
```

## Provider Registry

Riffer uses a registry to find providers by identifier:

```ruby
Riffer::Providers::Repository.find(:openai)
# => Riffer::Providers::OpenAI

Riffer::Providers::Repository.find(:amazon_bedrock)
# => Riffer::Providers::AmazonBedrock

Riffer::Providers::Repository.find(:anthropic)
# => Riffer::Providers::Anthropic

Riffer::Providers::Repository.find(:gemini)
# => Riffer::Providers::Gemini

Riffer::Providers::Repository.find(:google_cloud)
# => Riffer::Providers::GoogleCloud

Riffer::Providers::Repository.find(:anthropic_vertex)
# => Riffer::Providers::AnthropicVertex

Riffer::Providers::Repository.find(:openrouter)
# => Riffer::Providers::OpenRouter

Riffer::Providers::Repository.find(:mock)
# => Riffer::Providers::Mock
```

Tier 2 providers are found by their [identifier](#available-providers) in the same way.

## Provider-Specific Guides

- [Amazon Bedrock](AMAZON_BEDROCK.md) - Claude and other models via AWS
- [Anthropic](ANTHROPIC.md) - Claude models via Anthropic API
- [OpenAI](OPENAI.md) - GPT models
- [Mock](MOCK_PROVIDER.md) - Mock provider for testing
- [Custom Providers](CUSTOM_PROVIDERS.md) - Creating your own provider
- [Gemini](GEMINI.md) - Gemini models via Google GenAI API
- [Google Cloud](GOOGLE_CLOUD.md) - Gemini and Claude models on Agent Platform (formerly Vertex AI)
- [OpenRouter](OPENROUTER.md) - Unified gateway across many vendors
