# Amazon Bedrock Provider

The Amazon Bedrock provider connects to AWS Bedrock for Claude and other foundation models.

## Installation

Add the AWS SDK gem to your Gemfile:

```ruby
gem 'aws-sdk-bedrockruntime'
```

## Configuration

### IAM Authentication (Recommended)

Configure your AWS credentials using standard AWS methods (environment variables, IAM roles, etc.):

```ruby
Riffer.configure do |config|
  config.amazon_bedrock.region = 'us-east-1'
end
```

`region` resolves in order: the `region:` [constructor argument](../CONFIGURATION.md#provider-constructor-arguments) → `Riffer.config.amazon_bedrock.region` → the AWS SDK's own resolution (`AWS_REGION`, `AWS_DEFAULT_REGION`, shared config). Leaving it unset in riffer defers to the SDK rather than failing.

### Bearer Token Authentication

For API token authentication:

```ruby
Riffer.configure do |config|
  config.amazon_bedrock.region = 'us-east-1'
  config.amazon_bedrock.api_token = ENV['BEDROCK_API_TOKEN']
end
```

### Custom client

AWS auth beyond the bearer token or default credential chain (profiles, STS, IRSA), plus retries, timeouts, and endpoints, is configured on your own `Aws::BedrockRuntime::Client`:

```ruby
Riffer.configure do |config|
  config.amazon_bedrock.client = Aws::BedrockRuntime::Client.new(
    region: 'us-east-1',
    credentials: Aws::AssumeRoleCredentials.new(role_arn: ENV['BEDROCK_ROLE_ARN'], role_session_name: 'riffer'),
    retry_limit: 5
  )
end
```

The setting accepts a client instance or a no-argument `Proc`, resolved on every LLM call — see [Configuration → Provider Clients](../CONFIGURATION.md#provider-clients).

## Supported Models

Use Bedrock model IDs in the `amazon_bedrock/model` format:

```ruby
# Claude models
model 'amazon_bedrock/us.anthropic.claude-haiku-4-5-20251001-v1:0'
model 'amazon_bedrock/us.anthropic.claude-sonnet-4-5-20250929-v1:0'
model 'amazon_bedrock/us.anthropic.claude-opus-4-5-20251101-v1:0'

# Other foundation models available in Bedrock
model 'amazon_bedrock/amazon.titan-text-express-v1'
```

## Model Options

Options are passed through to the [Bedrock Converse API](https://docs.aws.amazon.com/sdk-for-ruby/v3/api/Aws/BedrockRuntime/Client.html#converse-instance_method). Use the nested structures the API expects.

### inference_config

Controls generation parameters:

```ruby
model_options inference_config: {
  max_tokens: 4096,
  temperature: 0.7,
  top_p: 0.95,
  stop_sequences: ["\n\nHuman:"]
}
```

### additional_model_request_fields

Model-specific parameters (e.g., `top_k` for Claude):

```ruby
model_options additional_model_request_fields: {
  top_k: 250
}
```

### cache_control

Enable prompt caching for models that support it (Claude, Nova). Riffer mirrors Anthropic's automatic caching with two Converse `cachePoint` blocks:

- A **static** checkpoint at the end of the stable prefix — after the system array, or after the tools when there is no system prompt — so system instructions and tool definitions are reused across every call.
- A **moving** checkpoint after the last content block of the final message (a user turn or a batch of tool results). Bedrock looks back roughly 20 content blocks from a checkpoint for the longest cached prefix, so the second and later calls in a tool loop, and later turns in a conversation, read the accumulated conversation from cache instead of re-billing it at the full input rate.

```ruby
# 5-minute TTL (default)
model_options cache_control: {type: "ephemeral"}

# 1-hour TTL (model-dependent; Bedrock validates support)
model_options cache_control: {type: "ephemeral", ttl: "1h"}
```

Both checkpoints share the same `ttl`. Caching is opt-in: omit `cache_control` and no cachePoint is sent. A checkpoint is only honored once the content before it clears the model's minimum token count (see the per-model limits in the [AWS prompt caching guide](https://docs.aws.amazon.com/bedrock/latest/userguide/prompt-caching.html)) and is silently ignored below it, so short conversations may see no cache reads at first. On models that don't support `cachePoint`, the Converse request errors. Verify hits via `response.token_usage.cache_read_tokens`, which should grow with each step of an agent loop as the conversation accumulates.

## Example

```ruby
Riffer.configure do |config|
  config.amazon_bedrock.region = 'us-east-1'
end

class AssistantAgent < Riffer::Agent
  model 'amazon_bedrock/us.anthropic.claude-haiku-4-5-20251001-v1:0'
  instructions 'You are a helpful assistant.'
  model_options inference_config: {temperature: 0.7, max_tokens: 4096}
end

agent = AssistantAgent.new
puts agent.generate("Explain cloud computing")
```

## Streaming

```ruby
agent.stream("Tell me about AWS services").each do |event|
  case event
  when Riffer::StreamEvents::TextDelta
    print event.content
  when Riffer::StreamEvents::TextDone
    puts "\n[Complete]"
  when Riffer::StreamEvents::ToolCallDone
    puts "[Tool: #{event.name}]"
  end
end
```

## Tool Calling

Bedrock provider converts tools to the Bedrock tool_config format:

```ruby
class S3ListTool < Riffer::Tool
  description "Lists objects in an S3 bucket"

  params do
    required :bucket, :string, description: "The S3 bucket name"
    optional :prefix, :string, description: "Object prefix filter"
  end

  def call(context:, bucket:, prefix: nil)
    # Implementation
    text("Found 10 objects in #{bucket}")
  end
end

class AWSAgent < Riffer::Agent
  model 'amazon_bedrock/us.anthropic.claude-haiku-4-5-20251001-v1:0'
  uses_tools [S3ListTool]
end
```

## Deferred Tools (experimental)

Converse has no native deferred loading, so an agent with [deferred tools](../AGENTS.md#deferred_tools-experimental) on Bedrock needs the [gateway strategy](../AGENTS.md#deferred-tools-strategy-experimental), `deferred_tools [...], strategy: :gateway`; without it, each `generate` or `stream` raises `Riffer::ArgumentError` before sending a request. Every request then has one extra tool in `tool_config.tools`, the [gateway](../TOOLS.md#the-gateway-strategy), and the model calls a loaded tool through it, so the tool list stays the same and a load keeps the [`cache_control`](#cache_control) prompt cache. Calls come back under the real tool's name.

## Reasoning Models

Claude models on Bedrock can think before they answer. Enable extended thinking through `additional_model_request_fields`:

```ruby
class ThinkAgent < Riffer::Agent
  model 'amazon_bedrock/us.anthropic.claude-haiku-4-5-20251001-v1:0'
  model_options inference_config: {max_tokens: 2048},
    additional_model_request_fields: {thinking: {type: "enabled", budget_tokens: 1024}}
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

The reasoning is kept on the assistant message as [reasoning parts](../MESSAGES.md#reasoning), whether you call `generate` or `stream`. Read it with `response.reasoning`, or as plain text with `reasoning_text` on the message. Bedrock sometimes redacts part of Claude's reasoning. Those parts are stored and sent back like any other, but they have no readable text, so `reasoning_text` leaves them out.

When an agent sets [`reasoning`](../AGENTS.md#reasoning), riffer sends Claude's fields inside `additional_model_request_fields`: adaptive thinking at that level's effort, or `thinking: {type: "disabled"}` for `:off`. When it isn't set, riffer sends nothing and the model's own default applies. Some models can't turn thinking off and reject `:off`; see [Models that always think](../CATALOG.md#models-that-always-think). Other model families (Nova, OpenAI) and Claude 4.5 and earlier need a [catalog](../CATALOG.md#reasoning) entry with their own fields.

### Reasoning Replay

Riffer sends the reasoning back to Bedrock on every later turn, with the turn's reasoning, text and tool calls in the order Bedrock returned them. Claude signs each reasoning block over everything before it, so some models reject a reordered or edited history with a 400. How much of it Claude uses depends on the model; some only use the reasoning from the current tool-calling turn. For tool calls, sending it back is required: when thinking is enabled, Claude needs its earlier reasoning back to carry on after a tool result. You don't have to do anything; it happens as long as the assistant messages stay in the history.

If you persist sessions, keep the reasoning when you store messages (see [Messages — Reasoning](../MESSAGES.md#reasoning)). If you drop it, later turns lose the model's earlier reasoning, and a tool-calling turn with thinking enabled may be rejected.

Only reasoning that Bedrock produced is sent back to Bedrock. A conversation that switches providers midway still works: reasoning from other providers is kept on the messages but left out of Bedrock requests.

## File Support

Bedrock accepts file attachments either as raw bytes, or as `s3://` URIs passed straight through to Converse — Bedrock fetches the S3 object itself:

```ruby
file = Riffer::Messages::User::FilePart.from_url("s3://my-bucket/document.pdf", media_type: "application/pdf")
response = provider.generate_text(
  prompt: "Summarize this document",
  model: "us.anthropic.claude-haiku-4-5-20251001-v1:0",
  files: [file]
)
```

A user message's files are sent before its text, because Converse rejects a `cachePoint` placed straight after a file block.

Converse requires every document to have a name, unique across the request, made only of letters, digits, single spaces, hyphens, parentheses and square brackets, and at most 200 characters long. Riffer builds it from the file's `filename`: the extension is dropped, other characters become hyphens, the name is cut to 200 characters, a document without a filename is named `document`, and a repeated name gets a counter (`invoice`, `invoice (2)`). The model can see the name.

Any other URL scheme (e.g. `https://`) isn't something Bedrock accepts as a reference, so Bedrock gets the raw bytes: the agent downloads the file — see [File Downloads](../CONFIGURATION.md#file-downloads) for the `allow_downloads` policy this requires — and a direct `generate_text` or `stream_text` call raises `Riffer::FileDataMissingError` unless the file has `data:` or `bytes:`.

## Message Format

The provider converts Riffer messages to Bedrock format:

| Riffer Message | Bedrock Format                                  |
| -------------- | ----------------------------------------------- |
| `System`       | Added to `system` array as `{text: ...}`        |
| `User`         | `{role: "user", content: [{text: ...}]}`        |
| `Assistant`    | `{role: "assistant", content: [...]}`           |
| `Tool`         | `{role: "user", content: [{tool_result: ...}]}` |

## Direct Provider Usage

```ruby
provider = Riffer::Providers::AmazonBedrock.new

response = provider.generate_text(
  prompt: "Hello!",
  model: "us.anthropic.claude-haiku-4-5-20251001-v1:0",
  temperature: 0.7
)

puts response.content
```

## Response Headers

Bedrock uses the AWS SDK rather than riffer's HTTP client, so the client's [`provider_metadata`](CUSTOM_PROVIDERS.md#from-response-headers) hook doesn't apply. For `generate_text`, a subclass can read the headers from the SDK response:

```ruby
class MyBedrock < Riffer::Providers::AmazonBedrock
  private

  def extract_provider_metadata(response, params, request:)
    {"request_id" => response.context.http_response.headers["x-amzn-requestid"]}.compact
  end
end
```

AWS errors are raised as the SDK's own classes, not `Riffer::APIError`.

## AWS IAM Permissions

Ensure your IAM role/user has the following permissions:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "bedrock:InvokeModel",
        "bedrock:InvokeModelWithResponseStream"
      ],
      "Resource": "arn:aws:bedrock:*::foundation-model/*"
    }
  ]
}
```
