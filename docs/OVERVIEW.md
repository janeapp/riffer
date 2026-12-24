# Overview

Riffer is a Ruby framework for building AI-powered applications and agents. It provides a complete toolkit for integrating Large Language Models (LLMs) into your Ruby projects.

## Core Concepts

### Agent

The Agent is the central orchestrator for AI interactions. It manages messages, calls the LLM provider, and handles tool execution.

```ruby
class MyAgent < Riffer::Agent
  model 'openai/gpt-5-mini'
  instructions 'You are a helpful assistant.'
end
```

See [Agents](AGENTS.md) for details.

### Tool

Tools are callable functions that agents can invoke to interact with external systems. They have structured parameter definitions and automatic validation.

```ruby
class WeatherTool < Riffer::Tool
  description "Gets the weather for a city"

  params do
    required :city, :string, description: "The city name"
  end

  def call(context:, city:)
    text(WeatherAPI.fetch(city))
  end
end
```

See [Tools](TOOLS.md) for details.

### Structured Output

Agents can return structured JSON responses that conform to a schema. The response is automatically parsed and validated. Schemas support nested objects (`:object`), typed arrays (`:array, of:`), arrays of arrays (`:array, of: [:integer]`), arrays of objects (`:array` with block), either/or shapes (`:any_of`), and arrays of either/or shapes (`:array, of: :any_of`):

```ruby
class SentimentAgent < Riffer::Agent
  model 'openai/gpt-5-mini'
  structured_output do
    required :sentiment, :string
    required :score, :number
    required :entities, :array, description: "Named entities" do
      required :name, :string
      required :type, :string, enum: ["person", "place", "org"]
    end
  end
end

response = SentimentAgent.generate('Analyze: "I love this!"')
response.structured_output  # => {sentiment: "positive", score: 0.95, entities: [...]}
```

See the [structured output section in Agents](AGENTS.md#structured_output) for details.

### Provider

Providers are adapters that connect to LLM services. They're grouped into [tiers](STABILITY.md#provider-tiers) by how they're tested.

Tier 1 providers are tested against the provider's API:

- **OpenAI** - GPT models via the OpenAI API
- **Amazon Bedrock** - Claude and other models via AWS Bedrock
- **Anthropic** - Claude models via the Anthropic API
- **Gemini** - Gemini models via the Gemini API
- **Google Cloud** - Gemini and Claude models on Agent Platform
- **OpenRouter** - Models from many vendors via one API

Tier 2 providers are **not tested against the vendor's API**. They're included because the vendor says it's compatible with an API spec Riffer supports:

- **Azure** - OpenAI and other models hosted on Azure
- **Alibaba Cloud** - Qwen models via Model Studio
- **Baseten** - Open models via Baseten Model APIs
- **Cerebras** - Open models on Cerebras hardware
- **DeepInfra** - Open models via DeepInfra
- **DeepSeek** - DeepSeek models via the DeepSeek API
- **Fireworks AI** - Open models via Fireworks AI
- **Groq** - Open models on Groq hardware
- **Hugging Face** - Models from many vendors via Inference Providers
- **MiniMax** - MiniMax models via the MiniMax API
- **Mistral** - Mistral models via the Mistral API
- **Moonshot AI** - Kimi models via the Kimi API
- **Nebius** - Open models via Nebius Token Factory
- **Novita AI** - Open models via Novita AI
- **Ollama** - Open models via Ollama's cloud
- **Perplexity** - Models from many vendors via the Orchestrator API
- **SambaNova** - Open models on SambaNova hardware
- **Together AI** - Open models via Together AI
- **Vercel AI Gateway** - Models from many vendors via one API
- **xAI** - Grok models via the xAI API
- **Z.ai** - GLM models via the Z.ai API

There's also a **Mock** provider for your tests, and you can [write your own](providers/CUSTOM_PROVIDERS.md) (Tier 3).

See [Providers](providers/PROVIDERS.md) for details.

### Messages

Messages represent the conversation between user and assistant. Riffer uses strongly-typed message objects:

- `Riffer::Messages::System` - System instructions
- `Riffer::Messages::User` - User input
- `Riffer::Messages::Assistant` - LLM responses
- `Riffer::Messages::Tool` - Tool execution results

See [Messages](MESSAGES.md) for details.

### Stream Events

When streaming responses, Riffer emits typed events:

- `TextDelta` - Incremental text chunks
- `TextDone` - Complete text
- `ToolCallDelta` - Incremental tool call arguments
- `ToolCallDone` - Complete tool call
- `ToolExecutionStart` - Tool call started running
- `ToolExecutionDone` - Tool call finished, with its result and duration
- `WebSearchStatus` - Web search progress updates
- `WebSearchDone` - Web search completion with sources

See [Stream Events](STREAM_EVENTS.md) for details.

## Architecture

```
User Request
     |
     v
+------------+
|   Agent    |  <-- Manages conversation flow
+------------+
     |
     v
+------------+
|  Provider  |  <-- Calls LLM API
+------------+
     |
     v
+------------+
|    LLM     |  <-- Returns response
+------------+
     |
     v
+------------+
|   Tool?    |  <-- Execute if tool call present
+------------+
     |
     v
Response
```

## Next Steps

- [Getting Started](GETTING_STARTED.md) - Quick start guide
- [Agents](AGENTS.md) - Agent configuration and usage
- [Tools](TOOLS.md) - Creating tools
- [Configuration](CONFIGURATION.md) - Global configuration
- [Tracing](TRACING.md) - OpenTelemetry span contract and host wiring
- [Evals](EVALS.md) - Evaluating agent quality with the `riffer-evals` add-on
- [Testing](TESTING.md) - Stubbing agents and tools in tests
- [Guardrails](GUARDRAILS.md) - Input/output validation
- [Skills](SKILLS.md) - Packaged agent capabilities
- [Serialization](SERIALIZATION.md) - Persisting and transferring agent definitions
