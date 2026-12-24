# Configuration

Riffer uses a centralized configuration system for provider credentials and settings.

## Global Configuration

Use `Riffer.configure` to set up provider credentials:

```ruby
Riffer.configure do |config|
  config.openai.api_key = ENV['OPENAI_API_KEY']
  config.openai.base_url = ENV['OPENAI_BASE_URL'] # Optional — gateways, proxies
  config.amazon_bedrock.region = 'us-east-1'
  config.amazon_bedrock.api_token = ENV['BEDROCK_API_TOKEN']
  config.anthropic.api_key = ENV['ANTHROPIC_API_KEY']
end
```

These settings apply to every instance of a provider. To give one instance its own, pass them to its [constructor](#provider-constructor-arguments).

Credential and endpoint settings — `amazon_bedrock.api_token` / `.region`, `anthropic.api_key` / `.base_url`, `azure.api_key` / `.endpoint`, `gemini.api_key` / `.base_url`, `google_cloud.project_id` / `.location`, `mistral.api_key` / `.base_url`, `openai.api_key` / `.base_url` / `.organization` / `.project`, `openrouter.api_key` — accept a `String` or `nil` and raise `Riffer::ArgumentError` naming the setting for anything else. An empty string is accepted; Amazon Bedrock treats it as unset. `client` is not validated (see [Provider Clients](#provider-clients)).

## Accessing Configuration

Access the current configuration via `Riffer.config`:

```ruby
Riffer.config.openai.api_key
# => "sk-..."

Riffer.config.amazon_bedrock.region
# => "us-east-1"

Riffer.config.anthropic.api_key
# => "sk-ant-..."
```

## Provider-Specific Configuration

For provider credentials and setup, see the individual [Provider guides](providers/PROVIDERS.md).

### Provider Clients

Out of the box, each provider builds a default SDK client from its configured credentials. For anything beyond credentials — timeouts, retries, proxies, gateways — assign your own client to `config.<provider>.client`, or pass it to one provider as [`client:`](#provider-constructor-arguments):

```ruby
Riffer.configure do |config|
  config.openai.client = Riffer::Providers::OpenAI::Client.new(
    api_key: ENV['OPENAI_API_KEY'],
    connection: Faraday.new(request: { open_timeout: 10, read_timeout: 30 })
  )
  config.gemini.client = Riffer::Providers::Gemini::Client.new(
    api_key: ENV['GEMINI_API_KEY'],
    connection: Faraday.new(request: { open_timeout: 10, read_timeout: 120 })
  )
end
```

Every provider accepts a client instance or a `Proc` returning one:

| Provider       | Setting                        | Default client built from credentials                                                          |
| -------------- | ------------------------------ | ---------------------------------------------------------------------------------------------- |
| OpenAI         | `config.openai.client`         | `Riffer::Providers::OpenAI::Client` (riffer-owned)                                             |
| Azure          | `config.azure.client`          | `Riffer::Providers::Azure::Client` (riffer-owned)                                              |
| Anthropic      | `config.anthropic.client`      | `Riffer::Providers::Anthropic::Client` (riffer-owned)                                          |
| Amazon Bedrock | `config.amazon_bedrock.client` | `Aws::BedrockRuntime::Client`                                                                  |
| Gemini         | `config.gemini.client`         | `Riffer::Providers::Gemini::Client` (riffer-owned, see below)                                  |
| Google Cloud   | `config.google_cloud.client`   | `Riffer::Providers::GoogleCloud::Client` (riffer-owned, see below)                             |
| OpenRouter     | `config.openrouter.client`     | `Riffer::Providers::OpenAI::Client` (riffer-owned, with the OpenRouter endpoint as `base_url`) |
| Mistral        | `config.mistral.client`        | `Riffer::Providers::OpenAI::Client` (riffer-owned, with the Mistral endpoint as `base_url`)    |

A `Proc` takes **no arguments** and is resolved on **every LLM call**, never cached by riffer — memoize inside the Proc when construction is expensive. This makes the Proc the right tool for:

- **Fork safety** (Puma clustered, Sidekiq swarm): a client built at boot holds sockets that break across `fork`; build (and cache) per process instead.
- **Expiring credentials** (Azure AD tokens, STS-vended keys): re-resolve before they go stale.

```ruby
Riffer.configure do |config|
  # Fork-safe shared client: one per process, built on first use after fork.
  config.anthropic.client = -> {
    ClientRegistry.anthropic_for(Process.pid)
  }

  # Re-resolved before the token goes stale.
  config.azure.client = -> {
    Riffer::Providers::Azure::Client.new(api_key: AzureAd.current_token, base_url: ENV['AZURE_OPENAI_ENDPOINT'])
  }
end
```

Because the Proc receives no arguments, it can only vary the client by process-wide state — it cannot route per agent or per request. To use a different account or endpoint, pass [constructor arguments](#provider-constructor-arguments) to the provider; for agents, see [Choosing a provider per agent](#choosing-a-provider-per-agent).

A configured client always wins over configured credentials: once `config.<provider>.client` is set, the credential members are unused, since riffer no longer builds the client.

### Falling through to the SDK

A credential you leave unset in riffer is omitted from the default client rather than passed as `nil`, so each vendor SDK still applies its own resolution. The AWS chains — region from `AWS_REGION` / `AWS_DEFAULT_REGION` / shared config, credentials from the environment, the shared credentials file, or an instance/task IAM role — all work with no riffer configuration at all.

The OpenAI and Azure providers use no vendor SDK. Riffer reads `OPENAI_API_KEY`, `OPENAI_BASE_URL`, `OPENAI_ORG_ID` and `OPENAI_PROJECT_ID` itself for the OpenAI provider when the matching `config.openai` setting is unset, and only `AZURE_OPENAI_API_KEY` and `AZURE_OPENAI_ENDPOINT` for Azure, raising `Riffer::ArgumentError` when a required one is missing. Their clients, `Riffer::Providers::OpenAI::Client` and `Riffer::Providers::Azure::Client`, take `headers:` and a `connection:` (see [Connections](#connections) and [OpenAI](providers/OPENAI.md)).

The OpenRouter provider uses no vendor SDK. Riffer reads `OPENROUTER_API_KEY` itself when `config.openrouter.api_key` is unset, and raises `Riffer::ArgumentError` when neither is set. It builds a `Riffer::Providers::OpenAI::Client` pointed at OpenRouter, which takes `headers:` and a `connection:` (see [Connections](#connections) and [OpenRouter](providers/OPENROUTER.md)).

The Mistral provider uses no vendor SDK. Riffer reads `MISTRAL_API_KEY` itself when `config.mistral.api_key` is unset, and raises `Riffer::ArgumentError` when neither is set. It builds a `Riffer::Providers::OpenAI::Client` pointed at Mistral's Responses API, which takes `headers:` and a `connection:` (see [Connections](#connections)).

The Anthropic provider uses no vendor SDK. Riffer reads `ANTHROPIC_API_KEY` and `ANTHROPIC_BASE_URL` itself when `config.anthropic.api_key` / `.base_url` are unset, and raises `Riffer::ArgumentError` when no key is found. Its client, `Riffer::Providers::Anthropic::Client`, takes `headers:` and a `connection:` (see [Connections](#connections) and [Anthropic](providers/ANTHROPIC.md)).

The Gemini provider has no vendor SDK, so riffer ships its own transport, `Riffer::Providers::Gemini::Client`, built on `Riffer::HTTP::Client` (see [Connections](#connections)). Its key falls back to `GEMINI_API_KEY` when `config.gemini.api_key` is unset, and raises `Riffer::ArgumentError` when neither is set. Anything implementing its two-method contract (`post`, `post_stream`) can be assigned to `config.gemini.client` — see [Gemini](providers/GEMINI.md).

The Google Cloud providers (`google_cloud` for Gemini, `anthropic_vertex` for Claude) share their own Agent Platform transport: `Riffer::Providers::GoogleCloud::Client`, also built on `Riffer::HTTP::Client`, is bound to one `project_id` and `location` and authenticates with `config.google_cloud.credentials`, or Application Default Credentials when unset. The default `"global"` location has no data-residency guarantee; see [Google Cloud → Locations and Data Residency](providers/GOOGLE_CLOUD.md#locations-and-data-residency) for pinning a location and for reaching several locations from one process.

### Connections

Clients built on `Riffer::HTTP::Client` send requests through a [Faraday](https://lostisland.github.io/faraday/) connection. The default uses Faraday's `net_http` adapter with a 10-second open timeout, a 600-second read timeout and no retries. To change any of that, pass your own connection as `connection:`. Riffer's defaults don't carry over to a connection you pass in, so set its timeouts yourself, in the form its adapter reads them. Riffer requests absolute URLs and sets the auth headers on each request, so the connection needs no `url:`.

To send extra headers, pass `headers:` to the client, or set them on the connection. Either way they go on every request and replace riffer's auth and version headers of the same name. A replaced auth header is sent as-is, never refreshed. Riffer always sets `content-type`, `accept` and `accept-encoding` itself.

For example, to retry rate limits and server errors with [faraday-retry](https://github.com/lostisland/faraday-retry):

```ruby
# Gemfile: gem "faraday-retry"
require "faraday/retry"

connection = Faraday.new(request: { open_timeout: 10, read_timeout: 300 }) do |f|
  f.request :retry,
    max: 2,
    methods: [:post],
    retry_statuses: [429, 500, 502, 503, 504, 529]
end
```

Retrying a streaming request is only safe before any data has arrived. If a retry restarts a stream that already yielded chunks, riffer raises `Riffer::Error` rather than yield them twice.

Streaming is tested with the default `net_http` adapter.

#### Streaming request bodies (experimental)

By default riffer serializes each request body into one String, which stays in memory until the request ends. For a file sent as base64, that String holds another copy of the file. With `stream_request_bodies`, riffer sends large strings straight from the params that already hold them, so it doesn't make that copy:

```ruby
Riffer.configure do |config|
  config.stream_request_bodies = true
end
```

It accepts booleans or `'true'`/`'false'`/`'1'`/`'0'`, and defaults to `false`. The request carries the same JSON, with a `content-length`. A body is streamed when it holds a string of at least 64 KB made of printable ASCII without `"` or `\`, such as unwrapped base64. Any other body is sent as a String.

How much memory this saves depends on the adapter: `net_http` and `net_http_persistent` read the body in slices, while some adapters read all of it first.

What changes for your connection:

- Middleware that reads the request body sees an object that responds to `read`, `rewind`, `size` and `to_s`, not a String.
- Riffer adds a small middleware, which gives each attempt its own reader of the body, to the connection you pass. It adds it when the client is built, whether or not the setting is on.
- Bodies are streamed only while that middleware is the last one. Adding middleware after the client is built turns streaming off for that client, and so does using the connection before any client is built on it.
- On a connection with Faraday's `:json` request middleware, riffer sends Strings, since that middleware would encode the object itself.
- An adapter that resends refused requests by itself may not resend a streamed body, so the request fails with a Faraday error instead.

The setting has no effect on Amazon Bedrock, whose request bodies the AWS SDK builds.

The feature is **experimental**: it can change in any minor release (see [Stability](STABILITY.md#experimental-features)).

#### Errors

- A non-success status raises `Riffer::APIError` (a `Riffer::Error`). `status` holds the HTTP status (`nil` for an error event inside a stream) and `body` the raw response text.
- Transport failures are raised as Faraday's own errors, such as `Faraday::TimeoutError` and `Faraday::ConnectionFailed` (both `Faraday::Error`s).

### Tool Runtime

Configure the default tool runtime for all agents:

```ruby
Riffer.configure do |config|
  config.tool_runtime = Riffer::Tools::Runtime::Threaded
end
```

| Value                             | Description                                                                                             |
| --------------------------------- | ------------------------------------------------------------------------------------------------------- |
| `Riffer::Tools::Runtime` subclass | Instantiated automatically (e.g., `Riffer::Tools::Runtime::Inline`, `Riffer::Tools::Runtime::Threaded`) |
| `Riffer::Tools::Runtime` instance | Custom runtime with specific options                                                                    |
| `Proc`                            | Dynamic resolution                                                                                      |

Per-agent configuration overrides this global default. See [Advanced Tool Configuration — Tool Runtime](TOOL_ADVANCED.md#tool-runtime) for details.

### Skills

Skills-related global configuration lives under `config.skills`.

#### Default activation tool

Override the tool the LLM calls to activate a skill. Defaults to `Riffer::Skills::ActivateTool`:

```ruby
Riffer.configure do |config|
  config.skills.default_activate_tool = MyCustomActivateTool
end
```

Per-agent override is available inside the `skills` block via `activate_tool MyCustomActivateTool`. See [Skills — Custom Activation Tool](SKILLS.md#custom-activation-tool).

#### Default backend

Set an app-wide default skills backend. Used by any agent that declares a `skills` block without specifying its own `backend`:

```ruby
Riffer.configure do |config|
  config.skills.default_backend = Riffer::Skills::FilesystemBackend.new(".skills")
end
```

Accepts a `Riffer::Skills::Backend` instance or a `Proc` that receives `context` and returns a backend. Defaults to `nil` — agents that don't set their own backend get no skills, matching pre-existing behavior. Per-agent backends override this default.

### Tracing

Tracing-related global configuration lives under `config.tracing`. Riffer emits spans only through the backend you assign to `config.tracing.backend` — there is **no auto-detection**. OpenTelemetry is a built-in backend you opt into explicitly with `Riffer::Tracing::Otel.build`; with no backend set every span is a silent no-op, and riffer carries no OTEL gem dependency either way.

```ruby
Riffer.configure do |config|
  config.tracing.enabled = ENV.fetch("RIFFER_TRACING_ENABLED", "true")
  # Opt into OpenTelemetry (uses the global tracer provider):
  config.tracing.backend = Riffer::Tracing::Otel.build
end
```

| Option             | Description                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `enabled`          | The kill switch, consulted on every span — flipping it at runtime takes effect immediately, short-circuiting to a no-op ahead of the backend. Accepts booleans or `'true'`/`'false'`/`'1'`/`'0'`. Defaults to `true`.                                                                                                                                                                                                                                                                                                                                                                                         |
| `capture_messages` | Opt-in capture of full message content on LLM-call spans (`gen_ai.input.messages`, `gen_ai.output.messages`, `gen_ai.system_instructions`) as GenAI-semconv JSON. Defaults to `false` — message content routinely carries sensitive data. File attachments serialize as metadata-only stubs (media type and name, never bytes), and riffer applies no size limit of its own — cap oversized attributes with the OTEL SDK attribute length limits.                                                                                                                                                             |
| `backend`          | The backend riffer routes spans through. Assign `Riffer::Tracing::Otel.build` (pass `provider:` to override the global tracer provider — e.g. an in-memory provider in tests), or any object satisfying the duck-typed contract (`in_span` / `current_context` / `with_context`) to route into a non-OTEL system (e.g. Datadog APM). Defaults to `nil` — a no-op. Raises `Riffer::ArgumentError` unless the value is `nil` or responds to all of `in_span`, `current_context`, and `with_context`. See [Tracing → Routing to a non-OpenTelemetry backend](TRACING.md#routing-to-a-non-opentelemetry-backend). |

### File Downloads

File downloads are configured under `config.files`. See [Messages — File Parts](MESSAGES.md#file-parts) for `FilePart` itself.

Riffer doesn't check file content. It carries each file's data, works out how the provider needs the file, and downloads it when the provider needs the bytes. Policy such as host allowlists, file counts, checksums or malware scans goes in [guardrails](GUARDRAILS.md#files).

```ruby
Riffer.configure do |config|
  config.files.allow_downloads = true
end
```

> **Warning:** The default downloader is basic and isn't meant for production. There, set your own [downloader](#custom-downloaders) that covers [what the default leaves out](#what-the-default-downloader-leaves-out).

In an agent run:

1. The `:before` guardrails run on every message, files included.
2. The agent asks the provider how it sends each file in the session's user messages (`provider.file_delivery(file)`): as a URL, as base64 or as raw bytes. Files sent as base64 or bytes that have no data, and files [loaded without their content](MESSAGES.md#saving-and-loading-files) however the provider sends them, go to the downloader in one batch, and riffer stores the result on each file in the form the provider needs.
3. The [`:after_files_download` guardrails](GUARDRAILS.md#process_downloaded_files) run, with the bytes on the files.
4. The provider is called.

Files sent as URLs are never downloaded, apart from a file loaded without its content, which has no URL and goes inline. The download runs once per run, before the first model call. `to_h` doesn't save downloaded data, so a restored session downloads again and both guardrail phases run again.

Providers never download. A direct `generate_text` or `stream_text` call runs no guardrails and downloads nothing: pass `data:` or `bytes:`, or use URL files with a provider that takes URLs. A file the provider sends as base64 or bytes that has no data, or a file loaded without its content, raises `Riffer::FileDataMissingError`. To download for a direct call yourself, use `provider.file_delivery(file)` and `Riffer.config.files.downloader.call(files)`. `call` returns the bytes without changing the files, so pass the provider a new `FilePart` built with `bytes:` and the file's `media_type`, `filename` and `sha256`.

| Option            | Description                                                                                                                                                                                                                |
| ----------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `allow_downloads` | Whether the agent may download files. With `false` (the default), a file that needs downloading raises `Riffer::FileDownloadsDisabledError`. Accepts booleans or `'true'`/`'false'`/`'1'`/`'0'`.                           |
| `downloader`      | The object that fetches files; it must respond to `#call(files)`. See [Custom downloaders](#custom-downloaders). Defaults to `Riffer::Files::Downloader.new`. Raises `Riffer::ArgumentError` unless it responds to `call`. |

A file that riffer can't send raises a `Riffer::FileError` subclass: `Riffer::FileUnsupportedError`, `Riffer::FileDownloadsDisabledError`, `Riffer::FileDownloadError`, `Riffer::FileDataMissingError` or `Riffer::FileEncodingError`.

#### The default downloader

`Riffer::Files::Downloader` fetches each file with Faraday's default adapter (`net_http` unless your app changes it), one file at a time, on a new connection each time. It:

- only fetches https URLs on public hosts, and checks each redirect the same way. See [Allowing http or internal hosts](#allowing-http-or-internal-hosts);
- follows up to 3 redirects, resolving a relative `Location` against the URL that sent it;
- raises `Riffer::FileDownloadError` for a URL it doesn't allow, a host it can't look up, a non-2xx response, too many redirects, or a Faraday error, with the original exception, if any, as `cause`;
- raises `Riffer::FileDataMissingError` for a file loaded without its content, which has no URL.

#### Allowing http or internal hosts

The default downloader looks up each https host and rejects it if any of its addresses is private, loopback, link-local (which includes cloud metadata endpoints such as `169.254.169.254`), unspecified or shared (`100.64.0.0/10`). To allow more, override the private `allowed?(uri)` method in a subclass. It gets the `URI` of the file and of every redirect:

```ruby
class InternalFilesDownloader < Riffer::Files::Downloader
  private

  def allowed?(uri)
    super || uri.host == "files.internal"
  end
end

Riffer.configure { |config| config.files.downloader = InternalFilesDownloader.new }
```

This allows `files.internal` over both http and https. Allow the hosts you need instead of returning `true`: file URLs often come from your users, and your server is what requests them.

#### What the default downloader leaves out

Riffer leaves these to your app. Cover them in a [custom downloader](#custom-downloaders):

- **Size.** It has no size cap, and reads the whole body into memory.
- **Time.** It sets no timeouts, so Net::HTTP's defaults apply: 60 seconds each to open, read and write. They apply to each read, not to the whole download, so a slow server can keep one going for much longer.
- **DNS rebinding.** It looks the host up once to check it and again to connect, so a hostile DNS server can answer with a public address first and an internal one second. To close this, connect to the address you checked, or block internal addresses in your network.
- **Checksums.** It never checks [`sha256`](#sha256).

#### Custom downloaders

A downloader gets the files that need bytes and returns their raw bytes (not base64) in the same order. Each file has a `url`, except a file [loaded without its content](MESSAGES.md#saving-and-loading-files), which your downloader supplies from your own storage. It isn't called when no file needs bytes. Any error fails the whole batch and reaches the caller unchanged; riffer doesn't handle partial results. It gets no `context:`, so anything that depends on the tenant goes in a `:before` guardrail that transforms the file, for example by presigning its URL.

The examples below subclass the default downloader, so they share [its gaps](#what-the-default-downloader-leaves-out). For example, a downloader that fetches up to four files at a time:

```ruby
class ParallelDownloader < Riffer::Files::Downloader
  def initialize(max_concurrency: 4)
    super()
    @max_concurrency = max_concurrency
  end

  def call(files)
    files.each_slice(@max_concurrency).flat_map do |group|
      threads = group.map do |file|
        Thread.new do
          super([file]).first
        rescue StandardError => e
          e
        end
      end
      results = threads.map(&:value)
      error = results.find { |result| result.is_a?(StandardError) }
      raise error if error

      results
    end
  end
end

Riffer.configure { |config| config.files.downloader = ParallelDownloader.new }
```

Each thread returns its error instead of raising it, so a failed file fails the batch only after every download in its group has finished.

Or one that checks each file's `sha256`:

```ruby
class ChecksumMismatchError < Riffer::FileError; end

class ChecksumDownloader < Riffer::Files::Downloader
  def call(files)
    super.zip(files).map do |bytes, file|
      raise ChecksumMismatchError, file.url if file.sha256 && Digest::SHA256.hexdigest(bytes) != file.sha256

      bytes
    end
  end
end

Riffer.configure { |config| config.files.downloader = ChecksumDownloader.new }
```

To get both, inherit `ChecksumDownloader` from `ParallelDownloader`. Custom downloaders and guardrails define their own errors, or subclass `Riffer::FileError`.

#### `sha256`

Riffer never checks `sha256`. Check it in a custom downloader, as above, or in an [`:after_files_download` guardrail](GUARDRAILS.md#files). A file sent as a URL never passes through riffer, so its `sha256` can't be checked, and whether a file goes out as a URL depends on the provider.

`sha256` is also what a downloader can look up a file [loaded without its content](MESSAGES.md#saving-and-loading-files) by.

### Model Catalog

List JSON catalog files that hold per-model reasoning mappings and pricing. Riffer ships no catalog, so without one, `reasoning` uses each provider's default mapping, and calls carry no cost.

```ruby
Riffer.configure do |config|
  config.catalog_files = ["config/riffer/models.json"]
end
```

| Option          | Description                                                                                                                        |
| --------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| `catalog_files` | Array of paths (Strings or Pathnames), loaded in order; later files override earlier ones. Built at the end of `Riffer.configure`. |

See [Model Catalog](CATALOG.md) for the file format, lookup, layering, and validation.

### Deprecations

A deprecated riffer call reports itself at least one release before it is removed. The report names the line in your code that made the call:

```
riffer: [example_method] Riffer.example_method is deprecated and will be removed; use Riffer.new_example_method. Called from app/agents/example_agent.rb:5.
```

`config.deprecations` decides what happens:

```ruby
Riffer.configure do |config|
  config.deprecations = ->(event) { Rails.logger.warn(event.to_s) }
end
```

| Value             | Description                                                                                                                                                           |
| ----------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `:warn` (default) | Prints the report to stderr with `Kernel.warn`, once per deprecation per calling line.                                                                                |
| `:raise`          | Raises `Riffer::DeprecationError` on every call, so a test suite fails on each test that makes one. See [Testing — Deprecations](TESTING.md#deprecations).            |
| `:silence`        | Reports nothing.                                                                                                                                                      |
| A callable        | Called with a `Riffer::Deprecation::Event` once per deprecation per calling line. The event has `id`, `message` and `location` (`"path:line"`); `to_s` is the report. |

Any other value raises `Riffer::ArgumentError`.

Each report starts with its deprecation id in brackets (`example_method` above), which is also `event.id`. `config.silenced_deprecations` takes a list of ids that every mode skips, callables included, so you can keep `:raise` on for everything except the deprecations you can't move off yet:

```ruby
Riffer.configure do |config|
  config.deprecations = :raise if Rails.env.local?
  config.silenced_deprecations = %i[example_method other_example]
end
```

It defaults to `[]`; anything but an Array of Symbols raises `Riffer::ArgumentError`.

### Future flags

`config.future` lets you turn on new behaviour before it becomes the default, so you can try it and adapt ahead of the breaking release that switches it on for everyone. Each flag has a setter named after it, so a flag named `example` is turned on with `config.future.example = true` inside `Riffer.configure`.

A flag accepts booleans, `'true'`/`'false'`/`'1'`/`'0'`, `1`/`0`, or `nil` (which turns an opt-in flag off); any other value raises `Riffer::ArgumentError`. Setting a flag Riffer doesn't know raises `NoMethodError`.

A flag goes through three stages:

1. **Opt-in.** The flag is off by default, and setting it to `true` turns the new behaviour on.
2. **Default.** A [breaking release](STABILITY.md#breaking-releases) makes the new behaviour the default. The flag always reads as on, and setting it reports a [deprecation](#deprecations) saying it's no longer needed and can be removed.
3. **Removed.** A release later the flag is gone, and setting it raises `NoMethodError`.

Riffer has no future flags right now.

### Message ID Strategy

Opt in to stable identifiers on every message for logging, persistence, or replay:

```ruby
Riffer.configure do |config|
  config.message_id_strategy = :uuidv7
end
```

| Value             | Description                                                                      |
| ----------------- | -------------------------------------------------------------------------------- |
| `:none` (default) | No id is generated; `message.id` returns `nil` and `:id` is omitted from `to_h`. |
| `:uuid`           | UUIDv4 via `SecureRandom.uuid`.                                                  |
| `:uuidv7`         | Time-ordered UUIDv7 via `SecureRandom.uuid_v7` (Ruby 3.3+).                      |

When the strategy is not `:none`, every `Riffer::Messages::Base` instance — user prompts, system instructions, assistant responses, and tool results — gets an auto-generated `id` at construction time. IDs are included in `message.to_h` when present and omitted when `nil`. Provider API payloads are unaffected; the `id` stays on the Ruby side.

When constructing a `Riffer::Agent::Session` from persisted history with the strategy enabled, supply ids on every seeded message yourself — Riffer never fabricates identifiers for pre-existing history. Messages built via the `Riffer::Messages::*` constructors auto-generate ids per the strategy, so as long as those constructors are used at message-creation time, ids flow through.

See [Messages — IDs](MESSAGES.md#ids) for more details.

## Agent-Level Configuration

Override global configuration at the agent level:

### model_options

Pass options to each LLM request:

```ruby
class MyAgent < Riffer::Agent
  model 'openai/gpt-5-mini'

  # These options are sent with every generate/stream call
  model_options temperature: 0.7, reasoning: 'medium'
end
```

### reasoning

Set how much the model thinks before it answers, with one setting that works on every provider:

```ruby
class MyAgent < Riffer::Agent
  model 'anthropic/claude-sonnet-4-6'
  reasoning :low # :off, :low, :medium, :high, :xhigh, or :max
end
```

Riffer maps the level to the provider's own params, from a [catalog](CATALOG.md#reasoning) entry or the provider's default. `model_options` are deep-merged over those params and win. See [Agents — reasoning](AGENTS.md#reasoning).

## Common Model Options

### OpenAI

| Option              | Description                                      |
| ------------------- | ------------------------------------------------ |
| `temperature`       | Sampling temperature (0.0-2.0)                   |
| `max_output_tokens` | Maximum tokens in response                       |
| `top_p`             | Nucleus sampling parameter                       |
| `reasoning`         | Reasoning effort level (`low`, `medium`, `high`) |
| `web_search`        | Enable web search (`true` or config hash)        |

```ruby
class MyAgent < Riffer::Agent
  model 'openai/gpt-5-mini'
  model_options temperature: 0.7, reasoning: 'medium'
end
```

### Amazon Bedrock

Options are passed through to the [Bedrock Converse API](https://docs.aws.amazon.com/sdk-for-ruby/v3/api/Aws/BedrockRuntime/Client.html#converse-instance_method).

| Option                            | Description                                                      |
| --------------------------------- | ---------------------------------------------------------------- |
| `inference_config`                | Hash with `max_tokens`, `temperature`, `top_p`, `stop_sequences` |
| `additional_model_request_fields` | Hash for model-specific params (e.g., `top_k` for Claude)        |

```ruby
class MyAgent < Riffer::Agent
  model 'amazon_bedrock/us.anthropic.claude-haiku-4-5-20251001-v1:0'
  model_options inference_config: {temperature: 0.7, max_tokens: 4096}
end
```

### Anthropic

| Option          | Description                                 |
| --------------- | ------------------------------------------- |
| `max_tokens`    | Maximum tokens in response                  |
| `thinking`      | Extended thinking config hash (Claude 3.7+) |
| `output_config` | Output config hash (e.g. `effort`)          |
| `web_search`    | Enable web search (`true` or config hash)   |

```ruby
class MyAgent < Riffer::Agent
  model 'anthropic/claude-haiku-4-5-20251001'
  model_options max_tokens: 4096
end

# With extended thinking (Claude 3.7+)
class ReasoningAgent < Riffer::Agent
  model 'anthropic/claude-haiku-4-5-20251001'
  model_options thinking: {type: "enabled", budget_tokens: 10000}
end

# With an output effort level
class EffortAgent < Riffer::Agent
  model 'anthropic/claude-opus-5'
  model_options output_config: {effort: "high"}
end
```

## Environment Variables

Recommended pattern for managing credentials:

```ruby
# config/initializers/riffer.rb (Rails)
# or at application startup

Riffer.configure do |config|
  config.openai.api_key = ENV.fetch('OPENAI_API_KEY') { raise 'OPENAI_API_KEY not set' }

  if ENV['BEDROCK_REGION']
    config.amazon_bedrock.region = ENV['BEDROCK_REGION']
    config.amazon_bedrock.api_token = ENV['BEDROCK_API_TOKEN']
  end
end
```

## Multiple Configurations

`Riffer.config` holds one set of credentials per provider. For different environments, branch at boot:

```ruby
Riffer.configure do |config|
  config.openai.client = if Rails.env.production?
    Riffer::Providers::OpenAI::Client.new(api_key: ENV['PRODUCTION_OPENAI_KEY'])
  else
    Riffer::Providers::OpenAI::Client.new(
      api_key: ENV['DEV_OPENAI_KEY'],
      connection: Faraday.new(request: { open_timeout: 10, read_timeout: 10 })
    )
  end
end
```

### Provider constructor arguments

To reach a second account, endpoint or region from the same process, pass the settings to the provider:

```ruby
provider = Riffer::Providers::Anthropic.new(api_key: tenant.api_key, base_url: 'https://gateway.example')
provider.generate_text(prompt: 'Hello!', model: 'claude-haiku-4-5-20251001')
```

| Provider                         | Settings                                         |
| -------------------------------- | ------------------------------------------------ |
| `OpenAI`                         | `api_key`, `base_url`, `organization`, `project` |
| `Azure`                          | `api_key`, `endpoint`                            |
| `Anthropic`, `Gemini`, `Mistral` | `api_key`, `base_url`                            |
| `AmazonBedrock`                  | `api_token`, `region`                            |
| `GoogleCloud`, `AnthropicVertex` | `project_id`, `location`, `credentials`          |
| `OpenRouter`                     | `api_key`                                        |

Each setting you leave out, or pass as `nil`, falls back to `Riffer.config` and then to the provider's environment variables. That applies to each setting on its own: an `OpenAI` provider given only an `api_key` still sends a configured `organization`, so pass everything that differs between the accounts.

A built-in provider keeps nothing from one call to the next, so several threads can share an instance. The exception is `Mock`, which hands out its stubbed responses in order.

Every built-in provider also takes:

- `client:`, a [client](#provider-clients) or a no-argument `Proc` returning one, resolved on every LLM call. It carries its own credentials, so any settings passed with it are ignored. `Mock` doesn't take one.
- `catalog:`, a `Riffer::Catalog` to read [pricing and reasoning](CATALOG.md) from instead of `config.catalog_files`. Build one with `Riffer::Catalog.load(["config/riffer/tenant_models.json"])`.

The provider picks its client in this order:

1. `client:`.
2. A client built from the settings, when you pass any. `config.<provider>.client` is skipped, because it would send the request under its own credentials.
3. `config.<provider>.client`.
4. A client built from `Riffer.config` and the environment.

### Choosing a provider per agent

An agent builds its provider from its model prefix, without arguments. To give an agent another account, set its [`provider`](AGENTS.md#provider):

```ruby
class InternalAgent < Riffer::Agent
  model 'openai/gpt-5-mini'
  provider Riffer::Providers::OpenAI.new(
    api_key: ENV.fetch('INTERNAL_OPENAI_KEY'),
    base_url: ENV.fetch('INTERNAL_GATEWAY')
  )
end
```

It also takes a lambda, which receives the agent's context, so each tenant can have its own account:

```ruby
class SupportAgent < Riffer::Agent
  model 'anthropic/claude-sonnet-5-6'
  provider ->(context) { Riffer::Providers::Anthropic.new(api_key: TENANT_KEYS.fetch(context[:tenant])) }
end
```

Read the key in a way that raises when it's missing, as `fetch` does here: a `nil` setting falls back to `Riffer.config`, so the agent would run on the shared account.

To select the account by model prefix instead, set the arguments in a subclass and register it under its own identifier:

```ruby
class InternalOpenAI < Riffer::Providers::OpenAI
  def initialize(api_key: ENV.fetch('INTERNAL_OPENAI_KEY'), base_url: ENV.fetch('INTERNAL_GATEWAY'), **)
    super
  end
end

Riffer::Providers::Repository.register(:internal_openai) { InternalOpenAI }
```

Agents then select it by model prefix (`model 'internal_openai/gpt-5-mini'`). The model and the generation parameters can also vary per agent:

```ruby
class ProductionAgent < Riffer::Agent
  model 'openai/gpt-5-mini'
end

class DevelopmentAgent < Riffer::Agent
  model 'openai/gpt-5-mini'
  model_options temperature: 0.0 # Deterministic for testing
end
```
