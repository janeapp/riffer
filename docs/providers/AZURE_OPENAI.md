# Azure OpenAI Provider

The Azure OpenAI provider connects to OpenAI models hosted on Azure. It is a thin subclass of the OpenAI provider that configures the Azure-specific endpoint and API key — all request building, streaming, and extraction logic is inherited.

## Installation

Turn on the `openai_http_client` [future flag](../CONFIGURATION.md#future-flags), the same flag as the [OpenAI provider](OPENAI.md#http-client), to send requests through riffer's own client, which needs no extra gem:

```ruby
Riffer.configure do |config|
  config.future.openai_http_client = true
end
```

Without the flag, the provider uses the deprecated [openai gem](#the-openai-gem-deprecated).

## Configuration

Credentials are resolved in order:

1. Global config (`Riffer.config.azure_openai.api_key` / `.endpoint`)
2. Environment variables (`AZURE_OPENAI_API_KEY` / `AZURE_OPENAI_ENDPOINT`)

The provider never reads `OPENAI_API_KEY` or `OPENAI_BASE_URL`, so an OpenAI key is never sent to Azure. With `config.future.openai_http_client` on, a missing key or endpoint raises `Riffer::ArgumentError`.

### Global config

```ruby
Riffer.configure do |config|
  config.azure_openai.api_key = ENV['AZURE_OPENAI_API_KEY']
  config.azure_openai.endpoint = ENV['AZURE_OPENAI_ENDPOINT']
end
```

### Custom client

Azure AD token auth, timeouts, and retries are configured on your own client. A `Proc` is the right shape for expiring AD tokens — it is resolved on every LLM call. With `config.future.openai_http_client` on, use `Riffer::Providers::AzureOpenAI::Client`, the [OpenAI client](OPENAI.md#http-client) with a required `base_url` and errors labelled `Azure OpenAI API error`:

```ruby
Riffer.configure do |config|
  config.azure_openai.client = -> {
    Riffer::Providers::AzureOpenAI::Client.new(api_key: AzureAd.current_token, base_url: ENV['AZURE_OPENAI_ENDPOINT'])
  }
end
```

The key or token is sent as `Authorization: Bearer`, and requests go to `<endpoint>/responses`. A riffer client you assign is used with or without the flag. With the flag on, an `OpenAI::Client` raises `Riffer::ArgumentError`.

See [Configuration → Provider Clients](../CONFIGURATION.md#provider-clients).

### Environment variables only

If `AZURE_OPENAI_API_KEY` and `AZURE_OPENAI_ENDPOINT` are set, no explicit configuration is needed:

```ruby
class MyAgent < Riffer::Agent
  model 'azure_openai/gpt-5-mini'
end
```

## Supported Models

Use any model deployed to your Azure OpenAI resource in the `azure_openai/model` format:

```ruby
model 'azure_openai/gpt-5.4'
model 'azure_openai/gpt-5-mini'
```

## Model Options

All model options from the OpenAI provider are supported:

### temperature

Controls randomness (0.0-2.0):

```ruby
model_options temperature: 0.7
```

### max_tokens

Maximum tokens in response:

```ruby
model_options max_tokens: 4096
```

### reasoning

Enables extended thinking (for supported models):

```ruby
model_options reasoning: 'medium'  # 'low', 'medium', or 'high'
```

The agent-level [`reasoning`](../AGENTS.md#reasoning) setting maps to this option the same way as on the [OpenAI provider](OPENAI.md#reasoning).

Reasoning is captured and replayed on later turns exactly as with the [OpenAI provider](OPENAI.md#reasoning-replay), except that parts are tagged `format: "azure-openai-v1"`. Azure only accepts reasoning produced by the same resource, so parts from the OpenAI provider are never sent to Azure, and Azure's are never sent to OpenAI.

### structured_output

Structured JSON output works identically to the OpenAI provider.

## Example

```ruby
Riffer.configure do |config|
  config.azure_openai.api_key = ENV['AZURE_OPENAI_API_KEY']
  config.azure_openai.endpoint = ENV['AZURE_OPENAI_ENDPOINT']
end

class SummaryAgent < Riffer::Agent
  model 'azure_openai/gpt-5-mini'
  instructions 'You are a summarization assistant. Be concise.'
  model_options temperature: 0.3
end

agent = SummaryAgent.new
puts agent.generate("Summarize the Ruby programming language in one paragraph.")
```

## Streaming

```ruby
agent.stream("Explain Ruby blocks").each do |event|
  case event
  when Riffer::StreamEvents::TextDelta
    print event.content
  end
end
```

## Tool Calling

Tool calling works identically to the OpenAI provider:

```ruby
class CalculatorTool < Riffer::Tool
  description "Performs basic math operations"

  params do
    required :operation, :string, enum: ["add", "subtract", "multiply", "divide"]
    required :a, :number, description: "First number"
    required :b, :number, description: "Second number"
  end

  def call(context:, operation:, a:, b:)
    result = case operation
    when "add" then a + b
    when "subtract" then a - b
    when "multiply" then a * b
    when "divide" then a / b
    end
    text(result.to_s)
  end
end

class MathAgent < Riffer::Agent
  model 'azure_openai/gpt-5-mini'
  uses_tools [CalculatorTool]
end
```

## Deferred Tools (experimental)

[Deferred tools](../AGENTS.md#deferred_tools-experimental) load the same way as on the [OpenAI provider](OPENAI.md#deferred-tools-experimental), through `additional_tools` input items. Microsoft documents these items for the Azure OpenAI Responses API in [Use tool search with the Azure OpenAI Responses API](https://learn.microsoft.com/en-us/azure/foundry/openai/how-to/tool-search#add-tools-at-a-specific-point-in-the-input), but riffer hasn't been tested against Azure. Which deployments accept them is up to Azure, and one that doesn't returns Azure's own error.

With the [gateway strategy](../AGENTS.md#deferred-tools-strategy-experimental), `deferred_tools [...], strategy: :gateway`, riffer sends the [gateway](../TOOLS.md#the-gateway-strategy) instead of loading them natively.

## Direct Provider Usage

```ruby
provider = Riffer::Providers::AzureOpenAI.new

response = provider.generate_text(
  prompt: "Hello!",
  model: "gpt-5-mini",
  temperature: 0.7
)

puts response.content
```

## The openai gem (deprecated)

Without `config.future.openai_http_client`, the provider sends requests through the openai gem and reports the `openai_gem_client` deprecation. A later breaking release removes this path; see [Providers → The openai gem](PROVIDERS.md#the-openai-gem-deprecated). Until then, the path needs the gem in your Gemfile:

```ruby
gem 'openai'
```

On the gem, assign an `OpenAI::Client` with the Azure endpoint as its `base_url` for a custom client:

```ruby
Riffer.configure do |config|
  config.azure_openai.client = -> {
    OpenAI::Client.new(api_key: AzureAd.current_token, base_url: ENV['AZURE_OPENAI_ENDPOINT'])
  }
end
```
