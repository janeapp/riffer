# Upgrading

Each breaking release has an upgrade guide below. See the [stability policy](https://riffer.ai/guides/stability/) for when breaking changes can happen. To try a breaking release's new behaviour early, turn on its [future flag](https://riffer.ai/guides/configuration/#future-flags).

## 0.72.0

### The default downloader rejects http and internal URLs

`Riffer::Files::Downloader` now only fetches https URLs on public hosts, redirects included. Anything else raises `Riffer::FileDownloadError`. This only affects you if `config.files.allow_downloads` is on and you use the default downloader or a subclass of it.

- **You download over http or from internal hosts:** allow those hosts in a subclass, and set it as `config.files.downloader`:

  ```ruby
  class InternalFilesDownloader < Riffer::Files::Downloader
    private

    def allowed?(uri)
      super || uri.host == "files.internal"
    end
  end
  ```

- **Your servers can't look up public hosts themselves**, for example because a proxy does it: the lookup fails and so does the download. Override `allowed?` without calling `super`.
- **Your tests stub the HTTP request:** the downloader now looks the host up first, so set a fake `config.files.downloader` in those tests, or stub the lookup too.

See [Allowing http or internal hosts](https://riffer.ai/guides/configuration/#allowing-http-or-internal-hosts).

## 0.71.0

### Deprecated provider APIs are removed

Everything here was deprecated in 0.68.0, 0.69.0 or 0.70.0. If your app and tests run on 0.70.0 without reporting any of the deprecations listed at the end of this section, you have nothing to change, apart from [saved agents](#saved-agents-with-an-azure_openai-model) you haven't loaded since.

| Removed                                                                      | Now                                                                                                                            | Use instead                                                             |
| ---------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------- |
| `Riffer::Providers::AzureOpenAI`, `...::AzureOpenAI::Client`                 | Raises `NameError`                                                                                                             | `Riffer::Providers::Azure`, `...::Azure::Client`                        |
| `config.azure_openai`                                                        | Raises `NoMethodError`                                                                                                         | `config.azure`                                                          |
| `model "azure_openai/my-gpt-prod"`                                           | Raises `Riffer::ArgumentError` (`Provider not found: azure_openai`)                                                            | `model "azure/my-gpt-prod"`                                             |
| `Repository.find(:azure_openai)`                                             | Returns `nil`                                                                                                                  | `Repository.find(:azure)`                                               |
| `"azure_openai/my-gpt-prod"` as a model key or alias in a catalog file       | Never matches an `azure/` model, so its pricing and reasoning don't apply                                                      | `"azure/my-gpt-prod"`                                                   |
| `config.future.openai_http_client=`, `config.future.openrouter_http_client=` | Raises `NoMethodError`                                                                                                         | Remove the line; riffer's own client has been the only one since 0.68.0 |
| The `global_client` hook                                                     | Never called. The configured client or `build_client` is used **without an error**; with neither, raises `NotImplementedError` | `client:` on the constructor, see [below](#updating-a-custom-provider)  |
| Provider hooks without the request                                           | Raise `ArgumentError` when the provider is called                                                                              | Hooks with the request, see [below](#updating-a-custom-provider)        |
| `@current_tools` and `@current_model` in a provider                          | Always `nil`                                                                                                                   | `request.options[:tools]` and `request.model`                           |

#### Updating a custom provider

This only affects you if you wrote a provider or override a hook of a built-in one. Take the client in the constructor, take the request in every hook, and read the tools and model from it:

```ruby
# Before
class AcmeProvider < Riffer::Providers::Base
  private

  def global_client = AcmeConfig.client

  def build_request_params(messages, model, options)
    { model: model, messages: convert_messages(messages), **options.slice(:temperature) }
  end

  def execute_generate(params) = client.chat(**params)

  def extract_content(response) = response.text

  def extract_tool_calls(response)
    response.tool_calls.map do |call|
      Riffer::Messages::Assistant::ToolCall.new(
        call_id: call.id, name: decode_tool_name(call.name, tools: @current_tools), arguments: call.arguments
      )
    end
  end

  def extract_token_usage(response)
    apply_pricing(Riffer::Providers::TokenUsage.new(input_tokens: response.input, output_tokens: response.output))
  end
end

# After
class AcmeProvider < Riffer::Providers::Base
  def initialize(client: AcmeConfig.client, **)
    super
  end

  private

  def build_request_params(request)
    { model: request.model, messages: convert_messages(request.messages), **request.options.slice(:temperature) }
  end

  def execute_generate(params, request:) = client.chat(**params)

  def extract_content(response, request:) = response.text

  def extract_tool_calls(response, request:)
    tools = request.options[:tools] || []
    response.tool_calls.map do |call|
      Riffer::Messages::Assistant::ToolCall.new(
        call_id: call.id, name: decode_tool_name(call.name, tools: tools), arguments: call.arguments
      )
    end
  end

  def extract_token_usage(response, request:)
    usage = Riffer::Providers::TokenUsage.new(input_tokens: response.input, output_tokens: response.output)
    apply_pricing(usage, request.model)
  end
end
```

The 0.70.0 notes have [every hook's new arguments](#provider-hooks-receive-the-request) and [more on replacing `global_client`](#overriding-global_client-is-deprecated).

Two old forms don't fail at the hook itself, so look for them:

- A `global_client` override does nothing. The provider uses its configured client or the one from `build_client` instead, which may have different credentials. With neither, it raises `NotImplementedError`.
- A hook with an optional extra argument, such as `extract_content(response, suffix = "")`, gets `{ request: request }` as that argument. Add `request:`.

#### Saved agents with an `azure_openai/` model

[Serialized agents](https://riffer.ai/guides/serialization/) saved with an `azure_openai/` model no longer load. They raise `Riffer::ArgumentError` (`Provider not found: azure_openai`). Loading and saving them again on 0.69 or 0.70 kept the old prefix, so rewrite the ones you store, or change the model as you load each one:

```ruby
saved = JSON.parse(json, symbolize_names: true)
saved[:model] = saved[:model].sub(%r{\Aazure_openai/}, "azure/")
agent = Riffer::Agent.from_h(saved)
```

#### Silenced deprecations

Drop `:azure_openai_class`, `:azure_openai_config`, `:azure_openai_prefix`, `:azure_openai_catalog`, `:future_openai_http_client`, `:future_openrouter_http_client`, `:provider_global_client` and `:provider_hook_arguments` from `config.silenced_deprecations`; nothing reports them any more.

## 0.70.0

### Overriding `global_client` is deprecated

Providers now take their settings, a client and a catalog as [constructor arguments](https://riffer.ai/guides/configuration/#provider-constructor-arguments). `Riffer::Providers::Anthropic.new` without arguments works as before.

A provider that overrides `global_client` still works and reports the `provider_global_client` deprecation; a later breaking release removes the hook. Pass `client:` to the constructor instead:

```ruby
# Before
class AcmeProvider < Riffer::Providers::Base
  private

  def global_client = AcmeConfig.client
end

# After
class AcmeProvider < Riffer::Providers::Base
  def initialize(client: AcmeConfig.client, **)
    super
  end
end
```

The default is read when the provider is built, where `global_client` ran on every request. If the client can change in between, use a `Proc`: `client: -> { AcmeConfig.client }`.

If you overrode `global_client` to return `nil`, so that a subclass of a built-in provider ignored the configured client, pass the settings instead: a provider given any of its own settings skips `config.<provider>.client`.

### Provider hooks receive the request

Provider hooks now receive the call they run for as an immutable `Riffer::Providers::Request` with `messages`, `model` and `options`. Riffer no longer keeps the current call on the provider instance, so the built-in providers can be shared across threads. `build_request_params` takes it as its only argument, and the other hooks as the `request:` keyword. This only affects you if you wrote a provider or override a hook of a built-in one.

| Before                                           | After                                                   |
| ------------------------------------------------ | ------------------------------------------------------- |
| `build_request_params(messages, model, options)` | `build_request_params(request)`                         |
| `execute_generate(params)`                       | `execute_generate(params, request:)`                    |
| `execute_stream(params, yielder)`                | `execute_stream(params, yielder, request:)`             |
| `extract_token_usage(response)`                  | `extract_token_usage(response, request:)`               |
| `extract_content(response)`                      | `extract_content(response, request:)`                   |
| `extract_tool_calls(response)`                   | `extract_tool_calls(response, request:)`                |
| `extract_parts(response)`                        | `extract_parts(response, request:)`                     |
| `extract_reasoning(response)`                    | `extract_reasoning(response, request:)`                 |
| `extract_finish_reason(response)`                | `extract_finish_reason(response, request:)`             |
| `extract_model(response)`                        | `extract_model(response, request:)`                     |
| `extract_provider_metadata(response, params)`    | `extract_provider_metadata(response, params, request:)` |

```ruby
# Before
class AcmeProvider < Riffer::Providers::OpenAI
  private

  def build_request_params(messages, model, options)
    super(messages, model, options.merge(store: false))
  end

  def extract_content(response)
    super.strip
  end
end

# After
class AcmeProvider < Riffer::Providers::OpenAI
  private

  def build_request_params(request)
    super(request.with(options: request.options.merge(store: false)))
  end

  def extract_content(response, request:)
    super.strip
  end
end
```

A hook with the old arguments still works, `super` calls included, and reports the `provider_hook_arguments` deprecation; a later breaking release stops calling hooks that way. An override that forwards everything with `*` counts as one, since it drops the keyword; use `(*, **)` or `(...)`. An override that accepts `**` counts as already moved, so its `super` call has to pass `**` on. You can move one hook at a time, in any order. Until every hook is moved, don't share that provider between threads.

These aren't adapted, and raise `ArgumentError` until you change them:

- A hook wrapped with `alias_method`, in a built-in provider or in your own subclass. The method under its new name takes the request too, so pass it on, or override the hook and call `super` instead.
- Your own method calling a built-in hook, such as `extract_content(response)`, once the provider has no old hooks left. Pass `request:`.
- An override of a private helper that now takes more arguments: `apply_pricing(usage, model)`, `pricing_rates(model)` and the built-in providers' `build_token_usage(usage, request)`.

The `@current_tools` and `@current_model` instance variables were never part of the public API, but custom providers read them. They're now set only for a provider that still has a hook with the old arguments, just before such a hook runs. Hooks that aren't in the table, such as `default_reasoning_options`, can't read them. Use `request.model` and `request.options[:tools]` instead (plus `request.options[:deferred_tools]` if your provider loads deferred tools natively), and pass the model to `apply_pricing(usage, request.model)` if you call it.

## 0.69.0

### Azure OpenAI is renamed to Azure

Azure serves models from other vendors through the same APIs as OpenAI's, so the provider is now called Azure. Each old name in the table still works in this release and reports a [deprecation](https://riffer.ai/guides/configuration/#deprecations), and a later breaking release removes it.

| Old                                                                                                         | New                                                    | Deprecation id         |
| ----------------------------------------------------------------------------------------------------------- | ------------------------------------------------------ | ---------------------- |
| `Riffer::Providers::AzureOpenAI`, `...::AzureOpenAI::Client`                                                | `Riffer::Providers::Azure`, `...::Azure::Client`       | `azure_openai_class`   |
| `config.azure_openai`                                                                                       | `config.azure`                                         | `azure_openai_config`  |
| `model "azure_openai/my-gpt-prod"`, `Repository.find(:azure_openai)`                                        | `model "azure/my-gpt-prod"`, `Repository.find(:azure)` | `azure_openai_prefix`  |
| `"azure_openai/my-gpt-prod"` as a model key or alias in a [catalog file](https://riffer.ai/guides/catalog/) | `"azure/my-gpt-prod"`                                  | `azure_openai_catalog` |

The `AZURE_OPENAI_API_KEY` and `AZURE_OPENAI_ENDPOINT` environment variables, the `azure.ai.openai` tracing value and the `azure-openai-v1` reasoning format keep their names. API errors now start with `Azure API error` instead of `Azure OpenAI API error`.

[Serialized agents](https://riffer.ai/guides/serialization/) saved with an `azure_openai/` model still load, report `azure_openai_prefix`, and keep that model when saved again. Riffer 0.68 and earlier can't load an agent saved with `azure/`, so if you store agents or pass them between processes, upgrade every process before you change the model string.

`defined?(Riffer::Providers::AzureOpenAI)` now returns nil and `Riffer::Providers.const_defined?(:AzureOpenAI)` returns false; referencing the constant still works.

### Params no longer accept Ruby classes as types

`required`, `optional`, `of:` and `variant` take only type symbols, in tool params and structured output alike. 0.57.0 deprecated the Ruby classes. Passing one now raises `Riffer::ArgumentError` naming the symbol to use, and `Riffer::Params::Boolean` is gone, so referencing it raises `NameError`.

| Before                                               | Now        |
| ---------------------------------------------------- | ---------- |
| `String`                                             | `:string`  |
| `Integer`                                            | `:integer` |
| `Float`                                              | `:number`  |
| `Riffer::Params::Boolean`, `TrueClass`, `FalseClass` | `:boolean` |
| `Array`                                              | `:array`   |
| `Hash`                                               | `:object`  |
| `Riffer::Params::AnyOf`                              | `:any_of`  |

```ruby
# Before
params do
  required :city, String
  optional :tags, Array, of: String
end

# After
params do
  required :city, :string
  optional :tags, :array, of: :string
end
```

Saved agents and JSON Schemas already use the symbols, so they load unchanged. Drop `:param_class_types` from `config.silenced_deprecations`; nothing reports it any more.

### Deprecated file settings and errors are removed

These were deprecated in 0.60.0, and riffer has ignored them since 0.64.0. See the [0.64.0 notes](#0640) for what to use instead.

- `config.future.file_downloads` is gone: setting it raises `NoMethodError`.
- `config.files.max_bytes`, `timeout`, `max_per_message` and `runner` are gone: setting or reading one raises `NoMethodError`.
- `Riffer::TooManyFilesError`, `Riffer::FileTooLargeError` and `Riffer::FileChecksumMismatchError` are gone: referencing one raises `NameError`.

Drop `:future_file_downloads`, `:files_max_bytes`, `:files_timeout`, `:files_max_per_message`, `:files_runner` and `:file_error_constants` from `config.silenced_deprecations`; nothing reports them any more.

## 0.68.0

### OpenAI, Azure OpenAI and OpenRouter no longer use the openai gem

The `config.future.openai_http_client` behaviour from 0.66.0 and the `config.future.openrouter_http_client` behaviour from 0.67.0 are now the only ones. The OpenAI and Azure OpenAI providers send requests through `Riffer::Providers::OpenAI::Client` and `Riffer::Providers::AzureOpenAI::Client`, and OpenRouter through `Riffer::Providers::OpenAI::Client` pointed at OpenRouter, all built on `Riffer::HTTP::Client`. Request bodies are unchanged.

If you had both flags on, the providers behave the same. Either way, remove both flags from your config, whatever their value: setting either, even to `false`, now only reports the `future_openai_http_client` or `future_openrouter_http_client` deprecation. Riffer no longer loads the openai gem, so drop `gem 'openai'` from your Gemfile unless your own code uses it, and drop `:openai_gem_client` and `:openrouter_gem_client` from `config.silenced_deprecations`; nothing reports them any more.

If you had a flag off, the "With the flag" columns of the [0.67.0](#openrouter-moves-off-the-openai-gem) and [0.66.0](#openai-and-azure-openai-move-off-the-openai-gem) tables now apply to you. In short:

| Before                                                                                                    | Now                                                                                                                                                                                                                     |
| --------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| An `OpenAI::Client` in `config.openai.client`, `config.azure_openai.client` or `config.openrouter.client` | Raises `Riffer::ArgumentError`, directly or from a Proc. Assign `Riffer::Providers::OpenAI::Client` (or `Riffer::Providers::AzureOpenAI::Client` for Azure) and set timeouts, retries and proxies on its `connection:`. |
| `rescue OpenAI::Errors::APIStatusError`                                                                   | `rescue Riffer::APIError`, which carries `status` and `body`; connection failures raise `Faraday::Error`.                                                                                                               |
| The gem retried failed requests twice                                                                     | No retries by default. Add [faraday-retry](https://github.com/lostisland/faraday-retry) through `connection:`; see [Connections](https://riffer.ai/guides/configuration/#connections).                                  |
| `OPENAI_CUSTOM_HEADERS`                                                                                   | Not read; pass `headers:` to the client.                                                                                                                                                                                |
| An in-stream error event                                                                                  | Raises `Riffer::APIError` (status `nil`) with the event or chunk as its body.                                                                                                                                           |

A provider subclassing `Riffer::Providers::OpenAI`, `Riffer::Providers::AzureOpenAI` or `Riffer::Providers::OpenRouter` overrides `build_client` and returns a riffer client; a `build_client` that returns an `OpenAI::Client` raises `Riffer::ArgumentError`. The private `build_http_client`, `build_gem_client` and `http_client?` methods are gone, so move an override of `build_http_client` to `build_client`. `Riffer::Providers::OpenAI::GemTransport` and `Riffer::Providers::OpenRouter::GemTransport` are removed.

## 0.67.0

### OpenRouter moves off the openai gem

This release adds the `config.future.openrouter_http_client` [future flag](https://riffer.ai/guides/configuration/#future-flags). Apart from the deprecation warning below and the note on custom subclasses at the end of this section, nothing changes until you turn it on; a later breaking release makes it the default and stops using the openai gem for OpenRouter. With it on, the OpenRouter provider sends requests through riffer's own HTTP client, `Riffer::Providers::OpenAI::Client` pointed at OpenRouter, built on `Riffer::HTTP::Client`. Request bodies are unchanged. See [OpenRouter → HTTP Client](https://riffer.ai/guides/providers/openrouter/#http-client).

```ruby
Riffer.configure do |config|
  config.future.openrouter_http_client = true
end
```

Without the flag, every request the OpenRouter provider sends through an `OpenAI::Client`, whether riffer built it or you configured it, reports the `openrouter_gem_client` deprecation. A `Riffer::Providers::OpenAI::Client` you assign to `config.openrouter.client` is used with or without the flag, with no warning.

| Before                                                                                              | With the flag                                                                                                                                                                                                                                 |
| --------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `config.openrouter.client = OpenAI::Client.new(api_key:, base_url: "https://openrouter.ai/api/v1")` | `Riffer::Providers::OpenAI::Client.new(api_key:, base_url: Riffer::Providers::OpenRouter::BASE_URL, label: "OpenRouter", headers:, connection:)`. An `OpenAI::Client`, directly or from a Proc, raises `Riffer::ArgumentError`.               |
| `rescue OpenAI::Errors::APIStatusError`                                                             | `rescue Riffer::APIError`, which carries `status` and `body`; connection failures raise `Faraday::Error`. Without the flag, the gem's `OpenAI::Errors` classes are raised as before; neither they nor `Faraday::Error` are a `Riffer::Error`. |
| The gem retried failed requests twice                                                               | No retries by default. Add [faraday-retry](https://github.com/lostisland/faraday-retry) through `connection:`; see [Connections](https://riffer.ai/guides/configuration/#connections).                                                        |
| `timeout:` / `max_retries:` on the client                                                           | Set timeouts and retries on the Faraday `connection:`. The default is a 10-second open and 600-second read timeout.                                                                                                                           |
| `OPENAI_CUSTOM_HEADERS`                                                                             | Not read; pass `headers:` to the client.                                                                                                                                                                                                      |
| A missing API key raised the gem's `ArgumentError`                                                  | `Riffer::ArgumentError`, a subclass of `ArgumentError`.                                                                                                                                                                                       |
| An error chunk mid-stream raised the gem's `OpenAI::Errors::APIStatusError`                         | It raises `Riffer::APIError` (status `nil`) with the chunk as its body.                                                                                                                                                                       |

With the flag, riffer reads only `OPENROUTER_API_KEY`. Once your OpenAI, Azure OpenAI and OpenRouter traffic runs with their flags, drop `gem 'openai'` from your Gemfile if only these providers needed it.

A provider subclassing `Riffer::Providers::OpenRouter` whose `build_client` returns an `OpenAI::Client` keeps working without the flag, with the deprecation; with it, return a `Riffer::Providers::OpenAI::Client` with OpenRouter's `base_url`. With or without the flag, overrides of its private parsing methods now receive the parsed JSON response, a Hash with Symbol keys, instead of SDK objects.

## 0.66.0

### `deferred_tools` is a reserved context key

Passing your own `:deferred_tools` key in `context:` raises `Riffer::ArgumentError`, as `:skills` and `:token_usage` already do. 0.57.0 deprecated it. The key belongs to the agent's [deferred tools](https://riffer.ai/guides/tools/#loading-deferred-tools-experimental), which tools read as `context.deferred_tools`.

Rename your key, and read it under the new name:

```ruby
# Before
MyAgent.new(context: {deferred_tools: pending_jobs})
context[:deferred_tools]

# After
MyAgent.new(context: {pending_jobs: pending_jobs})
context[:pending_jobs]
```

Drop `:context_deferred_tools_key` from `config.silenced_deprecations`; nothing reports it any more.

### OpenAI and Azure OpenAI move off the openai gem

This release adds the `config.future.openai_http_client` [future flag](https://riffer.ai/guides/configuration/#future-flags). Apart from the deprecation warning below and the note on custom subclasses at the end of this section, nothing changes until you turn it on; a later breaking release makes it the default and stops using the openai gem for these providers. With it on, the OpenAI and Azure OpenAI providers send requests through riffer's own Responses API transport, `Riffer::Providers::OpenAI::Client` and `Riffer::Providers::AzureOpenAI::Client`, built on `Riffer::HTTP::Client`. Request bodies are unchanged. See [OpenAI → HTTP Client](https://riffer.ai/guides/providers/openai/#http-client).

```ruby
Riffer.configure do |config|
  config.future.openai_http_client = true
end
```

Without the flag, every request these providers send through an `OpenAI::Client`, whether riffer built it or you configured it, reports the `openai_gem_client` deprecation. A `Riffer::Providers::OpenAI::Client` or `Riffer::Providers::AzureOpenAI::Client` you assign to `config.openai.client` or `config.azure_openai.client` is used with or without the flag, with no warning.

| Before                                                                           | With the flag                                                                                                                                                                                                                                 |
| -------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `config.openai.client = OpenAI::Client.new(...)`                                 | `Riffer::Providers::OpenAI::Client.new(api_key:, base_url:, headers:, connection:)`. An `OpenAI::Client`, directly or from a Proc, raises `Riffer::ArgumentError`.                                                                            |
| `config.azure_openai.client = OpenAI::Client.new(api_key:, base_url: endpoint)`  | `Riffer::Providers::AzureOpenAI::Client.new(api_key:, base_url: endpoint)`                                                                                                                                                                    |
| `rescue OpenAI::Errors::APIStatusError`                                          | `rescue Riffer::APIError`, which carries `status` and `body`; connection failures raise `Faraday::Error`. Without the flag, the gem's `OpenAI::Errors` classes are raised as before; neither they nor `Faraday::Error` are a `Riffer::Error`. |
| The gem retried failed requests twice                                            | No retries by default. Add [faraday-retry](https://github.com/lostisland/faraday-retry) through `connection:`; see [Connections](https://riffer.ai/guides/configuration/#connections).                                                        |
| `timeout:` / `max_retries:` on the client                                        | Set timeouts and retries on the Faraday `connection:`. The default is a 10-second open and 600-second read timeout.                                                                                                                           |
| `OPENAI_CUSTOM_HEADERS`                                                          | Not read; pass `headers:` to the client.                                                                                                                                                                                                      |
| A missing API key raised the gem's `ArgumentError`                               | `Riffer::ArgumentError`, a subclass of `ArgumentError`. Azure also raises without an endpoint.                                                                                                                                                |
| An in-stream `error` event ended the stream with `Riffer::IncompleteStreamError` | It raises `Riffer::APIError` (status `nil`) with the event as its body.                                                                                                                                                                       |

With the flag, riffer still reads `OPENAI_API_KEY`, `OPENAI_BASE_URL`, `OPENAI_ORG_ID` and `OPENAI_PROJECT_ID` for the OpenAI provider, and only `AZURE_OPENAI_API_KEY` and `AZURE_OPENAI_ENDPOINT` for Azure. The OpenRouter provider keeps using the openai gem; once your OpenAI and Azure OpenAI traffic runs with the flag, drop `gem 'openai'` from your Gemfile if only those providers needed it.

A provider subclassing `Riffer::Providers::OpenAI` whose `build_client` returns an `OpenAI::Client` keeps working without the flag, with the deprecation; with it, return a `Riffer::Providers::OpenAI::Client`. With or without the flag, overrides of its private parsing methods now receive the parsed JSON response, a Hash with Symbol keys, instead of SDK objects.

## 0.64.0

### File downloads always go through the agent

The `config.future.file_downloads` behaviour from 0.60.0 is now the only one: the agent downloads files once per run, between the `:before` and `:after_files_download` guardrails; providers never download; and riffer checks no file content. See [File Downloads](https://riffer.ai/guides/configuration/#file-downloads).

If you had the flag on, the agent behaves the same. Either way, remove `config.future.file_downloads` from your config, whatever its value: setting it, even to `false`, now only reports the `future_file_downloads` deprecation.

The old path is gone, for everyone:

| Old                                                             | Instead                                                                                                                                                                                 |
| --------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `config.files.max_bytes`, `config.files.timeout`                | Set your own limits in a [custom downloader](https://riffer.ai/guides/configuration/#custom-downloaders). The default downloader has no size cap and uses Net::HTTP's default timeouts. |
| `config.files.max_per_message`, `Riffer::TooManyFilesError`     | Count files in a [`:before` guardrail](https://riffer.ai/guides/guardrails/#files).                                                                                                     |
| `config.files.runner`                                           | Download in parallel inside a custom downloader.                                                                                                                                        |
| A downloader with `call(url, max_bytes:, timeout:)`             | `call(files)`: it gets the `FilePart`s that need bytes and returns their raw bytes in the same order.                                                                                   |
| Riffer verifying `sha256:`, `Riffer::FileChecksumMismatchError` | Check it in a custom downloader or an [`:after_files_download` guardrail](https://riffer.ai/guides/guardrails/#files).                                                                  |
| `Riffer::FileTooLargeError`                                     | Raise your own error from a custom downloader.                                                                                                                                          |

The `config.files` options and error constants in the table still exist for this release, and still report their deprecations: riffer ignores the options and never raises the errors. A later release removes them. The old downloader contract and riffer's `sha256:` check are gone now: a downloader on the old contract is called with an Array of `FilePart`s and fails.

A downloader before:

```ruby
config.files.downloader = ->(url, max_bytes:, timeout:) { MyStore.read(url) }
```

After:

```ruby
config.files.downloader = ->(files) { files.map { |file| MyStore.read(file.url) } }
```

Other changes:

- Providers never download. A direct `generate_text` or `stream_text` call with a file the provider sends as base64 or bytes and that has no data raises `Riffer::FileDataMissingError`. Pass `data:` or `bytes:`, or download with `Riffer.config.files.downloader.call(files)` yourself.
- The default downloader fetches http as well as https, and follows redirects between them.
- A `sha256:` no longer makes riffer download a file the provider takes as a URL.
- Registering an `:after_files_download` guardrail no longer depends on any flag.

Drop `:files_downloader_contract` and `:files_sha256_check` from `config.silenced_deprecations`; nothing reports them any more.

## 0.61.0

### Evals move to the `riffer-evals` gem

`Riffer::Evals`, `Riffer::Config::Evals` and `config.evals` are gone from riffer, which deprecated them in 0.57.0. Evals now ship in the [`riffer-evals`](https://riffer.ai/guides/evals/) gem, which keeps the `Riffer::Evals` API, so evaluators and `Riffer::Evals::EvaluatorRunner.run` calls work unchanged once it's installed. Without it, referencing `Riffer::Evals` raises `NameError` and calling `config.evals` raises `NoMethodError`.

Add the gem next to riffer:

```ruby
gem "riffer"
gem "riffer-evals"
```

Bundler requires it for you; without Bundler's auto-require, `require "riffer/evals"`.

Move the default judge model to the gem's own config. Before:

```ruby
Riffer.configure do |config|
  config.evals.judge_model = "anthropic/claude-opus-4-5-20251101"
end
```

After:

```ruby
Riffer::Evals.configure do |config|
  config.judge_model = "anthropic/claude-opus-4-5-20251101"
end
```

Drop `:evals` and `:config_evals` from `config.silenced_deprecations`; nothing reports them any more.

The judge now runs through a `Riffer::Agent` with structured output instead of calling the provider with an `evaluation` tool, so `Riffer::Evals::Judge::EvaluationTool` is gone and `Riffer::Evals::Judge.new` takes `identifier:` in place of `tags:`. Its calls still carry `kind: "judge"` and the evaluator's identifier as `agent`, and now emit the same spans as any agent run (see [Tracing](https://riffer.ai/guides/tracing/)). A judge answer that doesn't match the schema raises `Riffer::Error` as before. If your judge model rejects native structured output, set `config.judge_structured_output_strategy = :prompted` in `Riffer::Evals.configure`, or `judge_structured_output_strategy :prompted` on an evaluator.

## 0.60.0

### File downloads move to the agent

This release adds the `config.future.file_downloads` [future flag](https://riffer.ai/guides/configuration/#future-flags). Apart from the deprecation warnings below, nothing changes until you turn it on; a later breaking release makes it the default and removes the old path. With it on, the agent downloads files before the first model call, file policy goes in guardrails, and riffer checks no file content. See [File Downloads](https://riffer.ai/guides/configuration/#file-downloads).

```ruby
Riffer.configure do |config|
  config.future.file_downloads = true
  config.files.allow_downloads = true
end
```

Turn the flag on before your agent classes load: registering an `:after_files_download` guardrail without it raises `Riffer::ArgumentError`.

Without the flag, each of these reports a deprecation. With the flag, do this instead:

| Before                                                          | With the flag                                                                                                                                                                                    |
| --------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `config.files.max_bytes`, `config.files.timeout`                | Ignored. The default downloader has no size cap and uses Net::HTTP's default timeouts; set your own limits in a [custom downloader](https://riffer.ai/guides/configuration/#custom-downloaders). |
| `config.files.max_per_message`, `Riffer::TooManyFilesError`     | Count files in a [`:before` guardrail](https://riffer.ai/guides/guardrails/#files).                                                                                                              |
| `config.files.runner`                                           | Ignored. Download in parallel inside a custom downloader.                                                                                                                                        |
| A downloader with `call(url, max_bytes:, timeout:)`             | `call(files)`: it gets the `FilePart`s that need bytes and returns their raw bytes in the same order.                                                                                            |
| Riffer verifying `sha256:`, `Riffer::FileChecksumMismatchError` | Check it in a custom downloader or an [`:after_files_download` guardrail](https://riffer.ai/guides/guardrails/#files).                                                                           |
| `Riffer::FileTooLargeError`                                     | Raise your own error from a custom downloader.                                                                                                                                                   |

A downloader before:

```ruby
config.files.downloader = ->(url, max_bytes:, timeout:) { MyStore.read(url) }
```

After:

```ruby
config.files.downloader = ->(files) { files.map { |file| MyStore.read(file.url) } }
```

Other changes with the flag:

- Providers never download. A direct `generate_text` or `stream_text` call with a file the provider sends as base64 or bytes and that has no data raises `Riffer::FileDataMissingError`. Pass `data:` or `bytes:`, or download with `Riffer.config.files.downloader.call(files)` yourself.
- The default downloader fetches http as well as https, and follows redirects between them.
- A `sha256:` no longer makes riffer download a file the provider takes as a URL.

With or without the flag, `defined?(Riffer::FileTooLargeError)` now returns nil and `Riffer.const_defined?(:FileTooLargeError)` returns false for the three deprecated error constants (`TooManyFilesError`, `FileTooLargeError`, `FileChecksumMismatchError`). Referencing them still works, with a deprecation warning.

## 0.59.0

### MCP client support is removed

Riffer no longer connects to MCP servers. 0.57.0 deprecated MCP client support, and this release removes it:

- `Riffer::Mcp` and everything under it, including `Riffer::Mcp.register`, `.unregister` and `.registrations`
- `Agent.use_mcp`, `Agent.mcp_configs` and `Agent::Config#mcp_configs`
- `config.mcp`, with its `credentials` and `discovery_runner` settings
- the `mcp_search` tool, and the `mcp_progressive_tools` and `discovered_tools` context keys

`mcp_progressive_tools` and `discovered_tools` are no longer reserved, so a `context:` hash can now pass them as ordinary keys. To find every call before you upgrade, run your suite on 0.57 with [deprecations raising](https://riffer.ai/guides/testing/#deprecations).

#### Calling an MCP server yourself

The [`mcp`](https://github.com/modelcontextprotocol/ruby-sdk) gem speaks the protocol, and ordinary riffer tools do the rest. Each part of the old client maps to a few lines of your own code:

| Before                                          | After                                                                                                                                                                                                |
| ----------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Riffer::Mcp.register` listing a server's tools | `MCP::Client#tools`, once per process, with one [`Riffer::Tool`](https://riffer.ai/guides/tools/) built per server tool                                                                              |
| `config.mcp.credentials`                        | A client connected with the user's token, passed in `context`                                                                                                                                        |
| `use_mcp :tag`, with `mcp_search`               | [`deferred_tools`](https://riffer.ai/guides/agents/#deferred_tools-experimental) plus a search tool that returns [`load_tools`](https://riffer.ai/guides/tools/#loading-deferred-tools-experimental) |
| `use_mcp :tag, progressive: false`              | `uses_tools`                                                                                                                                                                                         |
| Tags                                            | One `McpServer` per server; give each agent the servers' tools it should have, e.g. `GITHUB_MCP.tools + JIRA_MCP.tools`                                                                              |

Start with a class whose instances each stand for one server. An instance lists the server's tools once and builds a tool class for each:

```ruby
# Gemfile: gem "mcp"
require "mcp"

class McpServer
  def initialize(name:, url:, service_token:)
    @name = name
    @url = url
    @service_token = service_token
  end

  def tools
    @tools ||= connect(@service_token) { |client| client.tools.map { |tool| build(tool) } }.freeze
  end

  def connect(token)
    transport = MCP::Client::HTTP.new(url: @url, headers: { "Authorization" => "Bearer #{token}" })
    client = MCP::Client.new(transport: transport)
    client.connect
    yield client
  ensure
    transport&.close
  end

  private

  def build(mcp_tool)
    key = @name
    tool_name = "#{@name}__#{mcp_tool.name.gsub(/[^a-zA-Z0-9_-]/, "_")}"

    Class.new(Riffer::Tool) do
      identifier tool_name
      description mcp_tool.description.to_s.empty? ? mcp_tool.name : mcp_tool.description
      define_singleton_method(:parameters_schema) { |strict: false| mcp_tool.input_schema }

      define_method(:call) do |context:, **arguments|
        result = context[key].call_tool(tool: mcp_tool, arguments: arguments).fetch("result")
        content = result["content"].filter_map { |item| item["text"] }.join

        result["isError"] ? error(content) : text(content)
      end
    end
  end
end

GITHUB_MCP = McpServer.new(name: :github, url: "https://api.githubcopilot.com/mcp/", service_token: ENV.fetch("GITHUB_TOKEN"))
```

The service token lists the tools once per process. The tools have no `params`, so the server's own schema goes to the provider and the server validates the arguments. A server tool without a description is described by its name, since riffer requires one. OpenAI, Azure OpenAI and OpenRouter send every tool in strict mode, which rejects a schema unless each object sets `additionalProperties: false` and lists every property as required, and most MCP schemas don't. On those providers, defer the tools with [`strategy: :gateway`](https://riffer.ai/guides/agents/#deferred-tools-strategy-experimental), which never sends their schemas as tools, or rewrite the schema in `parameters_schema`. The name prefix keeps tool names from different servers apart. A result with `isError` goes back to the model as a tool error. A JSON-RPC error raises `MCP::Client::ServerError` from `call_tool`, which riffer returns to the model as an `:unhandled_error`.

The tools call the server through a client in the agent's context, under the server's name. Connect once per request with the user's own token, in place of the `credentials` callback, and every tool call in the run reuses that session. The connection closes when the block returns:

```ruby
GITHUB_MCP.connect(user.github_token) do |github|
  ResearchAgent.new(context: { github: github }).generate(prompt)
end
```

A transport's headers are fixed when it's built, so each user needs their own client; don't share one between requests. The default tool runtime makes one call at a time; with a concurrent [tool runtime](https://riffer.ai/guides/advanced-tools/#tool-runtime), a turn's calls use the client concurrently.

To give an agent every tool up front, the way `progressive: false` did, list them with `uses_tools`:

```ruby
class ResearchAgent < Riffer::Agent
  model "anthropic/claude-sonnet-4-6"
  uses_tools ->(context) { GITHUB_MCP.tools }
end
```

To hold them back until the model asks, the way `mcp_search` did, defer them and give the agent a search tool that loads the ones it finds:

```ruby
class FindGithubTools < Riffer::Tool
  description "Find GitHub tools for a task. Describe what you need to do in a few words."
  params { required :query, :string }

  def call(context:, query:)
    words = query.downcase.split
    matches = context.deferred_tools.select do |tool|
      words.any? { |word| "#{tool.name} #{tool.description}".downcase.include?(word) }
    end
    load_tools(matches.first(5))
  end
end

class ResearchAgent < Riffer::Agent
  model "anthropic/claude-sonnet-4-6"
  instructions "For anything on GitHub, use find_github_tools to get the tools you need."

  uses_tools [FindGithubTools]
  deferred_tools ->(context) { context[:github] ? GITHUB_MCP.tools : [] }
end
```

An agent without a GitHub connection gets no GitHub tools, which is what a `credentials` callback returning `nil` did. A loaded tool stays loaded for the rest of the conversation, including after the agent is [serialized](https://riffer.ai/guides/serialization/) and restored. To run these tools in a restored agent, pass `from_json` a `tool_resolver:` that returns the real classes, such as `->(descriptor) { (GITHUB_MCP.tools + [FindGithubTools]).find { |tool| tool.name == descriptor[:name] } }`, and the connected client in `context:`. Anthropic, OpenAI and Azure OpenAI load deferred tools natively; on any other provider, pass [`strategy: :gateway`](https://riffer.ai/guides/agents/#deferred-tools-strategy-experimental). Deferred tools are experimental, so this part of the recipe can change in a minor release.

## 0.58.0

### `config.pricing` is removed

`config.pricing` and `Riffer::Config::Pricing` are gone, and cost comes only from the [model catalog](https://riffer.ai/guides/catalog/). Calling `config.pricing` raises `NoMethodError`, and a model with no catalog pricing carries no cost (`token_usage.cost` is `nil`, and spans have no `riffer.cost`).

Move each rate into a catalog file and list it in `config.catalog_files`. Before:

```ruby
Riffer.configure do |config|
  config.pricing.set("anthropic/claude-sonnet-4-6", input: 3.0, output: 15.0, cache_read: 0.3, cache_write: 3.75)
  config.pricing.set(["openai/gpt-5.1", "azure_openai/my-gpt-prod"], input: 1.25, output: 10.0)
end
```

After:

```ruby
Riffer.configure do |config|
  config.catalog_files = ["config/riffer/models.json"]
end
```

```json
{
  "version": 1,
  "models": {
    "anthropic/claude-sonnet-4-6": {
      "pricing": { "input": 3.0, "output": 15.0, "cache_read": 0.3, "cache_write": 3.75 }
    },
    "openai/gpt-5.1": {
      "aliases": ["azure_openai/my-gpt-prod"],
      "pricing": { "input": 1.25, "output": 10.0 }
    }
  }
}
```

The rates and the cost formula are unchanged: prices per million tokens, with `cache_read` and `cache_write` optional. A `set` call with an array of ids becomes one entry, with the other ids listed under `aliases`. `Riffer.configure` loads the file at boot and raises `Riffer::ArgumentError` if it is missing or malformed. See [Model Catalog → Pricing](https://riffer.ai/guides/catalog/#pricing).
