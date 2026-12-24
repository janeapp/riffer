# Tracing

Riffer instruments its agent loop with [OpenTelemetry](https://opentelemetry.io/) spans, following the [GenAI semantic conventions](https://opentelemetry.io/docs/specs/semconv/gen-ai/). The emitted span shape — names, attributes, and hierarchy — is a public, versioned contract you can build dashboards, alerts, and cost reporting against. This page is the reference for that contract.

Riffer only _emits_ spans, and only through a backend you assign to `config.tracing.backend` — OpenTelemetry is the built-in option you opt into (the host application owns the SDK, exporter, sampling, and service naming — the standard OTEL split), but never a default. With no backend assigned, every span is a silent no-op and Riffer carries no OpenTelemetry gem dependency.

## Enabling tracing

Riffer emits spans only through a backend you assign to `config.tracing.backend` — it does **not** auto-detect OpenTelemetry. To use OTEL, add the SDK, configure an exporter, and assign Riffer's built-in OTEL backend with `Riffer::Tracing::Otel.build`.

```ruby
# Gemfile
gem "opentelemetry-sdk"
```

```ruby
require "opentelemetry/sdk"

OpenTelemetry::SDK.configure do |c|
  c.service_name = "my-agent-host"
end

Riffer.configure do |config|
  config.tracing.backend = Riffer::Tracing::Otel.build
end
```

`Riffer::Tracing::Otel.build` wraps the global `OpenTelemetry.tracer_provider` by default; pass `provider:` to wrap a specific one (an in-memory provider in tests, say). It returns `nil` — leaving tracing a no-op rather than raising — when the `opentelemetry-api` gem is absent or outside the supported range (>= 1.1, < 2), so the same configuration is safe on a host that doesn't bundle OTEL.

To see Riffer's spans on stdout while developing locally, wire in the console exporter:

```ruby
require "opentelemetry/sdk"

OpenTelemetry::SDK.configure do |c|
  c.service_name = "my-agent-host"
  c.add_span_processor(
    OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(
      OpenTelemetry::SDK::Trace::Export::ConsoleSpanExporter.new
    )
  )
end
```

Any backend that implements the OpenTelemetry Traces API then ingests Riffer's spans with no second pipeline. For real exporter and collector setup (OTLP, sampling, resource attributes), see the [OpenTelemetry Ruby docs](https://opentelemetry.io/docs/languages/ruby/). A host on a non-OTEL stack (e.g. Datadog APM) assigns its own backend instead — see [Routing to a non-OpenTelemetry backend](#routing-to-a-non-opentelemetry-backend).

The tracing knobs — the `enabled` kill switch, opt-in message-content capture, and the `backend` itself — live in [Configuration — Tracing](CONFIGURATION.md#tracing).

Spans are emitted under the instrumentation scope named `riffer`, versioned with the Riffer gem version. That scope version is the runtime signal for which release produced a span; see [Stability](#stability).

## Routing to a non-OpenTelemetry backend

OpenTelemetry is one backend, not the only one. A host already invested in another stack — Datadog APM, say — can route Riffer's spans into it with **no `opentelemetry-*` gem installed** by assigning its own backend to `config.tracing.backend` in place of `Riffer::Tracing::Otel.build`. Whatever you assign is the backend; there is no fallback and no auto-detection — an unset backend is a no-op.

```ruby
Riffer.configure do |config|
  config.tracing.backend = MyDatadogTracingBackend.new
end
```

The backend is duck-typed — any object satisfying the contract works, and the setter validates that it responds to `in_span`, `current_context`, and `with_context` (otherwise it raises `Riffer::ArgumentError`). It must respond to:

- `in_span(name, attributes:, kind:) { |span| … }` — open a span around the block, yield a span object, and return the block's value.
- `current_context` — return the active trace context (for re-attaching across fiber/thread boundaries), or `nil` when there is none.
- `with_context(context) { … }` — run the block with the given context active; a `nil` context passes straight through, so a span re-attached while tracing was dark stays harmless.

The yielded span must respond to `set_attribute(key, value)`, `add_event(name, attributes:)`, `record_exception(exception)`, `error!(description)`, and `recording?` — the same surface the OTEL span exposes. `Riffer::Tracing::NoOp` is the reference shape for both the backend and the span contract. The `enabled` kill switch is still honoured ahead of the backend: with `config.tracing.enabled = false`, spans short-circuit to the no-op without ever reaching a custom backend.

## Spans

Riffer emits five span types. A single agent run produces one `invoke_agent` span wrapping one `chat` span per model call, one `execute_tool` span per tool call, one `execute_guardrail` span per guardrail execution, and one `download_files` span when the agent downloads files, interleaved in execution order:

```
invoke_agent {agent}             INTERNAL
├─ execute_guardrail {name}      INTERNAL   (one per before-phase guardrail)
├─ download_files                INTERNAL   (when a file needs downloading)
├─ execute_guardrail {name}      INTERNAL   (one per after_files_download-phase guardrail)
├─ chat {model}                  CLIENT     (one per LLM call)
├─ execute_tool {tool}           INTERNAL   (one per tool call)
│   └─ (host spans nest here via around_tool_call / tool internals)
├─ execute_guardrail {name}      INTERNAL   (one per after-phase guardrail, after each response)
├─ chat {model}
└─ …
```

The `execute_tool` span opens _outside_ Riffer's `around_tool_call` hook, so any spans a host emits from that hook — or from inside the tool itself — nest beneath it. See [Advanced Tools](TOOL_ADVANCED.md) for the hook.

### Reading the attribute tables

Every attribute a span can carry is listed below, including the conditional ones — you can't query a key you don't know exists. The **Present** column tells you when to expect each:

- **`Always`** — emitted on every span of that type.
- **`On <something happened>`** (e.g. `On a tripwire`, `On failure`) — _path-conditional_: presence is itself a signal. If `riffer.tripwire.phase` is set, a guardrail tripped. Filter on these with confidence.
- **`When the provider reports it`** / **`When the caller set it`** — _best-effort_: may be absent even on a perfectly healthy span, because it depends on what the upstream provider returned or what options the caller passed. Guard or coalesce these in queries.

The contract promise is: **when present**, a key carries the documented meaning and type. It is _not_ a promise that every key appears on every span.

### Per-call tags (`riffer.tag.*`)

Any tags passed to `#generate` / `#stream` via `tags:` are stamped on **all five** span types as `riffer.tag.<key>` (string), so the per-span tables below omit them. They appear on every span the tagged call emits and are absent otherwise. Example: `tags: {team: "growth"}` adds `riffer.tag.team` → `"growth"` to the `invoke_agent`, `chat`, `execute_tool`, `execute_guardrail`, and `download_files` spans. The [default tags](AGENTS.md#default-tags) are always present, e.g. `riffer.tag.kind` → `"agent"` and `riffer.tag.agent` → the agent identifier. See [Per-Call Tags](AGENTS.md#per-call-tags) for the full surface and the per-provider request-metadata mapping.

## `invoke_agent {agent}` — the run span

`INTERNAL`. One per call to `Agent#generate` or `Agent#stream`. The span name suffix is the agent's identifier (e.g. `invoke_agent weather-agent`).

| Attribute                                  | Type   | Present                                                                     |
| ------------------------------------------ | ------ | --------------------------------------------------------------------------- |
| `gen_ai.operation.name`                    | string | Always (`"invoke_agent"`)                                                   |
| `gen_ai.agent.name`                        | string | Always — the agent's identifier                                             |
| `gen_ai.provider.name`                     | string | Always — see [provider names](#provider-names)                              |
| `gen_ai.request.model`                     | string | Always — the agent's configured model                                       |
| `riffer.steps`                             | int    | Always — number of LLM calls in the run                                     |
| `gen_ai.usage.input_tokens`                | int    | When an LLM call or a tool in the run reported usage                        |
| `gen_ai.usage.output_tokens`               | int    | When an LLM call or a tool in the run reported usage                        |
| `gen_ai.usage.cache_read.input_tokens`     | int    | When an LLM call or a tool reported cache reads                             |
| `gen_ai.usage.cache_creation.input_tokens` | int    | When an LLM call or a tool reported cache writes                            |
| `riffer.cost`                              | float  | When every LLM call and all tool-reported usage was priced                  |
| `riffer.outcome.reason`                    | string | Always — the `response.outcome.reason`                                      |
| `riffer.outcome.detail`                    | string | When `response.outcome.detail` is present                                   |
| `riffer.interrupt.reason`                  | string | On interrupt (e.g. approval needed, max steps)                              |
| `riffer.tripwire.guardrail`                | string | On a guardrail tripwire, when the guardrail is named                        |
| `riffer.tripwire.reason`                   | string | On a guardrail tripwire                                                     |
| `riffer.tripwire.phase`                    | string | On a guardrail tripwire (`"before"` / `"after"` / `"after_files_download"`) |
| `error.type`                               | string | On an unhandled exception                                                   |

The `riffer.tripwire.*` attributes are the run-level summary of the guardrail that halted the run; `riffer.tripwire.guardrail` carries the same name value as the blocking [`execute_guardrail`](#execute_guardrail-name--the-guardrail-span) span's `riffer.guardrail.name`, so the two join on a single key.

Usage on this span is the run total, aggregated across every step and including usage that [tools report](TOOLS.md#reporting-token-usage). See [Token usage](#token-usage-and-cost) for the trap this creates.

## `chat {model}` — the LLM call span

`CLIENT`. One per model call, in both `generate` and `stream`. The span name suffix is the model (e.g. `chat gpt-4`), or just `chat` when no model is set.

| Attribute                                  | Type     | Present                                                                       |
| ------------------------------------------ | -------- | ----------------------------------------------------------------------------- |
| `gen_ai.operation.name`                    | string   | Always (`"chat"`)                                                             |
| `gen_ai.provider.name`                     | string   | Always — see [provider names](#provider-names)                                |
| `gen_ai.request.model`                     | string   | When a model is set                                                           |
| `gen_ai.request.temperature`               | float    | When the caller set it                                                        |
| `gen_ai.request.max_tokens`                | int      | When the caller set `max_tokens` or `max_output_tokens`                       |
| `gen_ai.request.top_p`                     | float    | When the caller set it                                                        |
| `gen_ai.request.top_k`                     | int      | When the caller set it                                                        |
| `gen_ai.request.frequency_penalty`         | float    | When the caller set it                                                        |
| `gen_ai.request.presence_penalty`          | float    | When the caller set it                                                        |
| `gen_ai.request.seed`                      | int      | When the caller set it                                                        |
| `gen_ai.request.stop_sequences`            | string[] | When the caller set it                                                        |
| `riffer.request.reasoning_level`           | string   | When the agent sets [`reasoning`](AGENTS.md#reasoning)                        |
| `gen_ai.usage.input_tokens`                | int      | When the provider reported usage                                              |
| `gen_ai.usage.output_tokens`               | int      | When the provider reported usage                                              |
| `gen_ai.usage.cache_read.input_tokens`     | int      | When the provider reported cache reads                                        |
| `gen_ai.usage.cache_creation.input_tokens` | int      | When the provider reported cache writes                                       |
| `riffer.cost`                              | float    | When the call's model was priced                                              |
| `gen_ai.response.finish_reasons`           | string[] | When the provider reported a finish reason                                    |
| `riffer.finish_reason.raw`                 | string   | When the raw value differs from the normalized one                            |
| `gen_ai.response.model`                    | string   | When a model was requested or reported — the reported one, else the requested |
| `gen_ai.response.time_to_first_chunk`      | float    | Streaming only — seconds from request issuance to the first stream event      |
| `gen_ai.input.messages`                    | string   | When `capture_messages` is on (JSON; see [capture](#message-content-capture)) |
| `gen_ai.system_instructions`               | string   | When `capture_messages` is on and a system prompt exists                      |
| `gen_ai.output.messages`                   | string   | When `capture_messages` is on (JSON)                                          |
| `error.type`                               | string   | On an unhandled exception                                                     |

`gen_ai.response.finish_reasons` is an array of exactly one normalized value, from the fixed vocabulary `stop`, `length`, `tool_calls`, `content_filter`, `context_window`, `malformed_output`, `error`, `other`. When the provider's raw wire value carries more nuance than the normalized one, the raw string is preserved on `riffer.finish_reason.raw`.

`gen_ai.response.model` is the id the provider reported for the model that answered, such as the dated snapshot behind an alias or the model a router picked; when the provider reports none it is the requested model, as on the message (see [Messages — Response Model](MESSAGES.md#response-model)).

## `execute_tool {tool}` — the tool call span

`INTERNAL`. One per tool call the runtime handles, including one it refuses because its [deferred tool](TOOLS.md#loading-deferred-tools-experimental) hasn't been loaded. The span name suffix is the tool's name (e.g. `execute_tool get_weather`).

| Attribute                    | Type   | Present                                                                 |
| ---------------------------- | ------ | ----------------------------------------------------------------------- |
| `gen_ai.operation.name`      | string | Always (`"execute_tool"`)                                               |
| `gen_ai.tool.name`           | string | Always                                                                  |
| `gen_ai.tool.call.id`        | string | Always — the originating tool-call id                                   |
| `error.type`                 | string | On a tool error (see below)                                             |
| `gen_ai.tool.call.arguments` | string | When `capture_messages` is on (see [capture](#message-content-capture)) |
| `gen_ai.tool.call.result`    | string | When `capture_messages` is on                                           |

A tool failure comes in three shapes, distinguished by span status:

- **Handled error** — the tool call produced a deliberate error response, from the tool itself or from the runtime (an unknown tool, an unloaded deferred tool, malformed arguments). `error.type` carries the category and the **span status stays unset** (the run continues). The framework's categories are `unknown_tool`, `tool_not_loaded`, `validation_error`, `timeout_error`, and `execution_error`; a custom tool may set its own via `Riffer::Tools::Response.error(type:)`.
- **Unhandled error** — the tool raised an unanticipated `StandardError`. `error.type` is `unhandled_error`, the **span status is `ERROR`**, and the exception is recorded on the span. The run continues — the LLM receives the error response.
- **Host code raising** around the tool call (an `around_tool_call` hook, a tracing callback) propagates out of the run. `error.type` is the exception class name and the span status is `ERROR`.

This status convention is the same on `chat` and `invoke_agent`: an unhandled exception marks the span `ERROR` with the exception recorded; a handled outcome leaves the status unset.

## `execute_guardrail {name}` — the guardrail span

`INTERNAL`. One per guardrail execution; a guardrail registered for both phases runs — and emits a span — once in each. The span name suffix is the guardrail's name (e.g. `execute_guardrail profanity_filter`), from `Riffer::Guardrail#name` — the converted class name by default, overridable to relabel the span. This is the one Riffer span with **no `gen_ai.operation.name`**. A guardrail is not a GenAI semantic-convention operation, so the span stays entirely in Riffer's own namespace rather than squat an invented value on the standardized key.

| Attribute                 | Type   | Present                                                     |
| ------------------------- | ------ | ----------------------------------------------------------- |
| `riffer.guardrail.name`   | string | Always — the guardrail's name                               |
| `riffer.guardrail.phase`  | string | Always (`"before"` / `"after"` / `"after_files_download"`)  |
| `riffer.guardrail.action` | string | On a returned result (`"pass"` / `"transform"` / `"block"`) |
| `riffer.tripwire.reason`  | string | On a block — the block reason                               |
| `error.type`              | string | On an unhandled exception                                   |

`riffer.guardrail.*` holds the facts true of any execution — name, phase, action. A reason exists only on a block, so it reuses the run-level `riffer.tripwire.reason` key: one query finds the reason on both the per-guardrail span and the enclosing `invoke_agent` summary.

A block is a **handled outcome**: `riffer.guardrail.action` is `block` and the **span status stays unset** — the same convention `execute_tool` uses for a returned error response. Only a guardrail that **raises** sets `error.type` to the exception class name and marks the **span status `ERROR`** (with the exception recorded); on a raise no result is produced, so `riffer.guardrail.action` is absent.

## `download_files` — the file download span

`INTERNAL`. One per agent run that downloads files, around the call to `config.files.downloader`. A run where no file needs downloading has no `download_files` span. See [File Downloads](CONFIGURATION.md#file-downloads).

| Attribute            | Type   | Present                                   |
| -------------------- | ------ | ----------------------------------------- |
| `riffer.files.count` | int    | Always — the number of files in the batch |
| `error.type`         | string | On an unhandled exception                 |

## Example trace

A `generate` run where the model calls one tool, then answers — with one `before` guardrail and one `after` guardrail, using the OpenAI provider with `gpt-4`. The `after` guardrail runs once per model response, so it appears after each `chat`:

```
invoke_agent weather-agent          INTERNAL
  gen_ai.agent.name      = weather-agent
  gen_ai.provider.name   = openai
  gen_ai.request.model   = gpt-4
  riffer.steps           = 2
  gen_ai.usage.input_tokens  = 1240
  gen_ai.usage.output_tokens = 86
  riffer.cost                = 0.0423
├─ execute_guardrail input_filter   INTERNAL
│    riffer.guardrail.name   = input_filter
│    riffer.guardrail.phase  = before
│    riffer.guardrail.action = pass
├─ chat gpt-4                       CLIENT
│    gen_ai.request.model            = gpt-4
│    gen_ai.response.model           = gpt-4-0613
│    gen_ai.response.finish_reasons  = ["tool_calls"]
│    gen_ai.usage.input_tokens       = 612
│    gen_ai.usage.output_tokens      = 48
│    riffer.cost                     = 0.0212
├─ execute_guardrail output_filter  INTERNAL
│    riffer.guardrail.name   = output_filter
│    riffer.guardrail.phase  = after
│    riffer.guardrail.action = pass
├─ execute_tool get_weather         INTERNAL
│    gen_ai.tool.name     = get_weather
│    gen_ai.tool.call.id  = tc_42
├─ chat gpt-4                       CLIENT
│    gen_ai.request.model            = gpt-4
│    gen_ai.response.model           = gpt-4-0613
│    gen_ai.response.finish_reasons  = ["stop"]
│    gen_ai.usage.input_tokens       = 628
│    gen_ai.usage.output_tokens      = 38
│    riffer.cost                     = 0.0211
└─ execute_guardrail output_filter  INTERNAL
     riffer.guardrail.name   = output_filter
     riffer.guardrail.phase  = after
     riffer.guardrail.action = pass
```

## Token usage and cost

`gen_ai.usage.input_tokens` is the **total** prompt tokens for the call, **cache-inclusive**, per the GenAI semantic conventions. `gen_ai.usage.cache_read.input_tokens` and `gen_ai.usage.cache_creation.input_tokens` are **subsets of that total** — the portion served from, or written to, the provider's prompt cache. They are _not_ additional tokens; do not add them on top of `input_tokens`.

```
input_tokens                 = 1000
cache_read.input_tokens      =  800   → 800 of the 1000 were cache hits
                                        (≈ 200 billed as new input)
```

Riffer normalizes this across providers, so the number may differ from a provider's native API field. Anthropic's raw `input_tokens` _excludes_ the cache buckets — Riffer folds them in. OpenAI's already includes them. Either way the span value means the same thing.

**Don't double-count across spans.** Usage on a `chat` span is per-call; usage on the enclosing `invoke_agent` span is the run total already summed across every `chat`, plus any usage its [tools reported](TOOLS.md#reporting-token-usage). Aggregate one level or the other, never both. Summing `chat` spans leaves out usage from a tool that calls a model outside Riffer, because `execute_tool` spans carry no usage; the `invoke_agent` total includes it when the tool reports it. A tool that runs another agent and reports its usage counts it on both agents' `invoke_agent` spans, so when adding up runs, skip any `invoke_agent` span whose usage a tool reported to an enclosing one.

### Cost

`riffer.cost` is the modeled cost of one call (on a `chat` span) or a whole run (on the `invoke_agent` span). It lives in Riffer's own namespace because the GenAI semantic conventions define no cost attribute by design — Riffer never squats `gen_ai.*` for it. The attribute appears only when a [catalog](CATALOG.md#pricing) prices the model in use: Riffer ships no price table and never guesses, so an unpriced model simply carries no `riffer.cost`.

The value is **unitless on the wire** — Riffer attaches no currency. It is the sum of the per-token rates you configured, in whatever currency you expressed them, so a `riffer.cost` of `0.0123` means 0.0123 of that unit. The raw float is emitted unrounded; round for display in your backend, not before.

**Run cost is all-or-nothing.** The `riffer.cost` on an `invoke_agent` span is the sum of its per-call costs and the costs its tools reported, present only when **every** one of them was priced. A single unpriced call makes the run-level `riffer.cost` absent — costs sum with nil as absorbing, so Riffer reports no run total rather than a partial one that silently under-reports spend. The priced `chat` spans still each carry their own `riffer.cost`; sum those yourself if a partial is what you want.

## Message content capture

The prompt and completion content attributes — `gen_ai.input.messages`, `gen_ai.output.messages`, `gen_ai.system_instructions` on `chat`, and `gen_ai.tool.call.arguments` / `gen_ai.tool.call.result` on `execute_tool` — are **off by default** and gated behind `config.tracing.capture_messages`. Message content routinely carries sensitive data (including PHI); leave capture off unless your trace backend is an appropriate destination for it.

When enabled, content is serialized as GenAI-semconv JSON strings. File attachments serialize as metadata-only stubs (media type and name, never bytes). Riffer applies no size limit of its own — cap oversized attributes with the OTEL SDK's attribute length limits. See [Configuration — Tracing](CONFIGURATION.md#tracing) for the knob.

## Provider names

`gen_ai.provider.name` carries a GenAI-semconv well-known value where one exists, and the provider's identifier otherwise:

| Provider              | `gen_ai.provider.name` |
| --------------------- | ---------------------- |
| OpenAI                | `openai`               |
| Amazon Bedrock        | `aws.bedrock`          |
| Anthropic             | `anthropic`            |
| Gemini                | `gcp.gemini`           |
| Google Cloud (Gemini) | `gcp.vertex_ai`        |
| Google Cloud (Claude) | `gcp.vertex_ai`        |
| OpenRouter            | `openrouter`           |
| Alibaba Cloud         | `alibaba`              |
| Azure                 | `azure.ai.openai`      |
| Baseten               | `baseten`              |
| Cerebras              | `cerebras`             |
| DeepInfra             | `deepinfra`            |
| DeepSeek              | `deepseek`             |
| Fireworks AI          | `fireworks`            |
| Groq                  | `groq`                 |
| Hugging Face          | `hugging_face`         |
| MiniMax               | `minimax`              |
| Mistral               | `mistral_ai`           |
| Moonshot AI           | `moonshot_ai`          |
| Nebius                | `nebius`               |
| Novita AI             | `novita`               |
| Ollama                | `ollama`               |
| Perplexity            | `perplexity`           |
| SambaNova             | `sambanova`            |
| Together AI           | `together`             |
| Vercel AI Gateway     | `vercel`               |
| xAI                   | `x_ai`                 |
| Z.ai                  | `zai`                  |
| Mock                  | `mock`                 |

A custom provider that doesn't override the value defaults to the snake_cased form of its class name, so enabling tracing never breaks an otherwise-working provider.

## Stability

The span and attribute shape is a public, versioned contract, in two tiers:

- **`gen_ai.*`** tracks the OpenTelemetry GenAI semantic conventions, pinned to schema version `1.37.0`. That convention is still "Development" status upstream and its attribute names may change; Riffer absorbs such renames deliberately in a release, never silently, with a CHANGELOG entry.
- **`riffer.*`** is Riffer-owned (`riffer.steps`, `riffer.cost`, `riffer.outcome.*`, `riffer.interrupt.reason`, `riffer.tripwire.*`, `riffer.guardrail.*`, `riffer.finish_reason.raw`) and changes only through a normal version bump and CHANGELOG entry.

The semantic-convention schema version is a documented pin rather than a span attribute — the OpenTelemetry Ruby API can't attach a schema URL to a tracer. The runtime version signal is the instrumentation scope: every span carries scope name `riffer` at the gem version that emitted it. Pin the Riffer version your dashboards depend on, and watch the CHANGELOG for tracing entries before upgrading.

## Avoid double instrumentation

Riffer instruments the agent loop natively. Running a provider-level GenAI instrumentation gem (for example an OpenTelemetry contrib instrumentation for the underlying Anthropic or OpenAI client) _alongside_ Riffer duplicates the `chat` spans and double-counts token usage. Run one or the other, not both — disable the provider-level instrumentation when Riffer's loop spans are active.
