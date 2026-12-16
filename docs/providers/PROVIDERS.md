# Providers Overview

Providers are adapters that connect Riffer to LLM services. They implement a common interface for text generation and streaming.

## Available Providers

| Provider              | Identifier         | Gem Required                                     |
| --------------------- | ------------------ | ------------------------------------------------ |
| OpenAI                | `openai`           | None with [its flag](#the-openai-gem-deprecated) |
| Azure OpenAI          | `azure_openai`     | None with [its flag](#the-openai-gem-deprecated) |
| Amazon Bedrock        | `amazon_bedrock`   | `aws-sdk-bedrockruntime`                         |
| Anthropic             | `anthropic`        | None                                             |
| Gemini                | `gemini`           | None                                             |
| Google Cloud (Gemini) | `google_cloud`     | `googleauth`                                     |
| Google Cloud (Claude) | `anthropic_vertex` | `googleauth`                                     |
| OpenRouter            | `openrouter`       | None with [its flag](#the-openai-gem-deprecated) |
| Mock                  | `mock`             | None                                             |

## The openai gem (deprecated)

The OpenAI, Azure OpenAI and OpenRouter providers can send requests through riffer's own HTTP client, which needs no gem. Turn it on with their [future flags](../CONFIGURATION.md#future-flags):

```ruby
Riffer.configure do |config|
  config.future.openai_http_client = true     # OpenAI and Azure OpenAI
  config.future.openrouter_http_client = true # OpenRouter
end
```

Without the flags, these providers send requests through the openai gem, which then has to be in your Gemfile. That path is deprecated: it reports the `openai_gem_client` deprecation for OpenAI and Azure OpenAI, and `openrouter_gem_client` for OpenRouter. A later breaking release makes both flags the default and drops the gem.

A riffer client you assign to a provider's `client` setting, `Riffer::Providers::OpenAI::Client` or, for Azure OpenAI, `Riffer::Providers::AzureOpenAI::Client`, is used with or without its flag, with no warning, so you can move one provider at a time. [UPGRADING.md](https://github.com/janeapp/riffer/blob/main/UPGRADING.md) lists what changes with each flag: 0.66.0 for OpenAI and Azure OpenAI, 0.67.0 for OpenRouter.

## Model String Format

Agents specify providers using the `provider/model` format:

```ruby
class MyAgent < Riffer::Agent
  model 'openai/gpt-5-mini'                                           # OpenAI
  model 'azure_openai/gpt-5-mini'                                     # Azure OpenAI
  model 'amazon_bedrock/us.anthropic.claude-haiku-4-5-20251001-v1:0'  # Bedrock
  model 'anthropic/claude-haiku-4-5-20251001'                         # Anthropic
  model 'gemini/gemini-3.5-flash-lite'                                # Gemini
  model 'google_cloud/gemini-3.5-flash-lite'                          # Google Cloud (Gemini)
  model 'anthropic_vertex/claude-haiku-5-5'                           # Google Cloud (Claude)
  model 'openrouter/anthropic/claude-sonnet-4.6'                      # OpenRouter
  model 'mock/any'                                                    # Mock provider
end
```

## Credentials and Clients

Every credential comes from configuration: `Riffer::Providers::OpenAI.new` takes no arguments.

| Provider                       | Configured credentials                                            |
| ------------------------------ | ----------------------------------------------------------------- |
| OpenAI                         | `config.openai.api_key`, `config.openai.base_url`                 |
| Azure OpenAI                   | `config.azure_openai.api_key`, `config.azure_openai.endpoint`     |
| Anthropic                      | `config.anthropic.api_key`, `config.anthropic.base_url`           |
| Amazon Bedrock                 | `config.amazon_bedrock.api_token`, `config.amazon_bedrock.region` |
| Gemini                         | `config.gemini.api_key`, `config.gemini.base_url`                 |
| Google Cloud (Gemini, Claude)  | `config.google_cloud.project_id`, `.location`, `.credentials`     |
| OpenRouter                     | `config.openrouter.api_key`                                       |

Out of the box, each provider builds an SDK client from these credentials. Everything else — timeouts, retries, proxies, custom auth — is configured by assigning your own client (an instance, or a `Proc` resolved on every LLM call) to `Riffer.config.<provider>.client`. See [Configuration → Provider Clients](../CONFIGURATION.md#provider-clients).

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

Riffer::Providers::Repository.find(:azure_openai)
# => Riffer::Providers::AzureOpenAI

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

## Provider-Specific Guides

- [Amazon Bedrock](AMAZON_BEDROCK.md) - Claude and other models via AWS
- [Anthropic](ANTHROPIC.md) - Claude models via Anthropic API
- [OpenAI](OPENAI.md) - GPT models
- [Azure OpenAI](AZURE_OPENAI.md) - GPT models via Azure
- [Mock](MOCK_PROVIDER.md) - Mock provider for testing
- [Custom Providers](CUSTOM_PROVIDERS.md) - Creating your own provider
- [Gemini](GEMINI.md) - Gemini models via Google GenAI API
- [Google Cloud](GOOGLE_CLOUD.md) - Gemini and Claude models on Agent Platform (formerly Vertex AI)
- [OpenRouter](OPENROUTER.md) - Unified gateway across many vendors
