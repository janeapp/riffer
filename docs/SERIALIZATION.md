# Serialization

`Riffer::Agent::Serializer` turns a **resolved agent** into a provider-neutral data hash (`to_h`) and rebuilds an agent from that hash (`from_h`). The hash carries the agent **definition** — not the credentials or client it needs to reach a provider (see [Secrets](#secrets)). Use it to persist agent definitions outside of code, or to transfer them across a process/service boundary.

You normally reach it through the delegators on `Riffer::Agent`:

```ruby
data    = agent.to_h          # snapshot
rebuilt = Riffer::Agent.from_h(data) # reconstruct
```

The hash is plain data — symbol-keyed, JSON-safe. For the wire, use the JSON helpers, which handle generating and parsing for you:

```ruby
json    = agent.to_json       # or Riffer::Agent::Serializer.to_json(agent:)
rebuilt = Riffer::Agent.from_json(json)
```

The hash forms (`to_h` / `from_h`) are public too, if you want to embed the hash in a larger payload. `from_h` expects symbol keys, so parse with `JSON.parse(str, symbolize_names: true)` — or just use `from_json`, which does that for you.

### Runtime context

`from_h` / `from_json` accept an optional `context:` — the rebuilt agent's **runtime** context, exactly the value you'd pass to `Agent.new(context:)`. It is **not** used to re-resolve the serialized definition (that's already resolved); it's threaded into tool dispatch and read by tools/runtimes at call time. Pass it when a tool or a remote runtime needs per-call data — e.g. `context: { tenant: "acme" }` for multi-tenant dispatch, or Maestro passing `context: { agent: self }` so its runtime can call back. Omit it (defaults to empty) when nothing downstream reads context.

### Saving and resuming a conversation

The agent hash carries the agent **definition**, not its conversation (see [What does not transfer](#what-does-not-transfer)). Save the conversation separately with the session's own `to_h` / `to_json`, and pass the loaded session to `from_h` as `session:`:

```ruby
row = { agent: agent.to_h, session: agent.session.to_h }

session = Riffer::Agent::Session.from_h(row[:session])
agent = Riffer::Agent.from_h(row[:agent], session: session, tool_resolver: resolver, context: ctx)
agent.context.token_usage # restored
agent.generate            # runs any pending tool calls, then continues
```

`Session.from_json` / `session.to_json` do the same over JSON. The session hash carries its own version and the running token total:

```ruby
{
  schema_version: 1,                  # session format version
  messages:       [ { role: :system, content: "You are…", id: "…" }, … ], # each message's to_h
  token_usage:    { input_tokens: 812, output_tokens: 40 }                 # cumulative, or null before the first response
}
```

The session owns the cumulative token usage, so `agent.context.token_usage` reads and writes `agent.session.token_usage`, and saving the session saves the total. Each message saves as its [`to_h`](MESSAGES.md#parts), so a [file part](MESSAGES.md#saving-and-loading-files) keeps only what its `to_h` writes.

Pending tool calls aren't stored separately: they come from the history itself, so a conversation saved mid-turn (for example after an `interrupt!` on the assistant message) runs those calls once on the next `generate` or `stream`.

`Session.from_h` loads the history exactly as saved and doesn't repair it. `Agent.new` and `Agent.from_h` repair a session they're given: they keep the calls pending at the end of the history and drop any other unanswered tool call or unmatched tool result. To answer the pending calls with placeholders instead of running them, use [`discard_pending_tool_calls`](AGENT_LIFECYCLE.md#interrupt).

The rebuilt agent does not prepend anything to a session it's given, so the saved session supplies the system instruction message — which it does when it was saved from an agent. Omit `session:` and the rebuilt agent builds a fresh session, seeded with the hash's `instructions` and an empty history. `Session.from_h` raises `Riffer::Agent::Serializer::VersionError` on a `schema_version` it doesn't recognise.

## What the hash carries

```ruby
{
  schema_version:    1,                       # wire format version
  riffer_version:    "0.29.1",                # diagnostic only
  identifier:        "support_agent",
  model:             "openai/gpt-4o",         # resolved "provider/model" string
  instructions:      "You are…",              # resolved system prompt
  model_options:     { temperature: 0.2 },
  max_steps:         8,                        # integer; -1 = unlimited (see below)
  structured_output: { type: "object", … },   # JSON Schema, or null
  structured_output_strategy: :native,        # :native or :prompted ("native"/"prompted" over JSON)
  reasoning:         :low,                     # reasoning level, or null
  tools: [ { name:, description:, parameters_schema:, timeout: }, … ],
  deferred_tools: [ { name:, description:, parameters_schema:, timeout: }, … ], # [] when the agent has none
  deferred_tools_strategy: :native            # :native or :gateway ("native"/"gateway" over JSON)
}
```

### Resolved snapshot

`to_h` reads the agent's **resolved** state, not its raw configuration. By the time you call it, `Agent.new` has already evaluated any `Proc`-based `model`, `instructions`, `uses_tools`, or `deferred_tools` against the agent's own context — so the hash carries plain strings and data, never Procs. The receiver's `context:` drives runtime behavior (tool dispatch); it does **not** re-evaluate baked-in fields.

### Structured output

Structured output crosses as **provider-neutral JSON Schema** (`Riffer::Params#to_json_schema`), never a provider-rendered schema. `from_h` rebuilds a validating `Riffer::Params` via `Riffer::Params.from_json_schema`, so the rebuilt agent both constrains the model and can `parse_and_validate` responses — rendering provider-correct bytes at call time, the same way an in-code agent does.

`structured_output_strategy` carries the [strategy](AGENTS.md#structured-output-strategy-experimental) the agent was configured with, so a `:prompted` agent rebuilds as `:prompted`. A hash without the key decodes as `:native`.

### Deferred tools

`deferred_tools` carries the agent's [deferred tools](AGENTS.md#deferred_tools-experimental) as the same descriptors as `tools`, and `from_h` resolves them through the same `tool_resolver:`. A hash without the key, such as one saved by an earlier release, decodes as deferring nothing. An earlier release ignores the key, so it rebuilds an agent that has deferred tools without them; load agents with deferred tools only on a release that supports them.

`deferred_tools_strategy` carries the [strategy](AGENTS.md#deferred-tools-strategy-experimental) the agent was configured with, so a `:gateway` agent rebuilds as `:gateway`. A hash without the key decodes as `:native`.

Which deferred tools are loaded isn't part of the hash: riffer works it out from the `loaded_tools` on the conversation's [tool messages](MESSAGES.md#tool). Pass the restored history as `session:` and the loaded tools stay loaded. Riffer matches loads by tool name, so this works with body-less shells too. With the gateway strategy, each load is described from the definitions its `loaded_tools` snapshotted, so a tool whose description or parameters changed since it loaded, or that the agent no longer defers, still reads as it did then in that result.

## Reconstructing tools

Tools cross as `{name, description, parameters_schema, timeout}` descriptors — never code. How a descriptor becomes a runnable tool is controlled by the `tool_resolver:` you pass to `from_h`. The two common shapes:

### In-process (registry lookup)

When the rebuilt agent runs in the **same** codebase that defined the tools (e.g. persisting an agent definition and rehydrating it later), resolve each descriptor back to its real class:

```ruby
rebuilt = Riffer::Agent.from_h(data,
  tool_resolver: ->(descriptor) { MyToolRegistry.fetch(descriptor[:name]) })
```

The real classes carry their `#call` bodies, so the agent runs on the default `Inline` runtime — no further wiring.

### Distributed (body-less shells)

When the receiver holds **only the Riffer gem**, the default `tool_resolver` synthesizes body-less **tool shells**. A shell advertises the tool's schema to the LLM but has no `#call` — invoking it in-process raises. Riffer rebuilds the saved schema into `Riffer::Params`, so a shell sends the same strict schema as the original tool to providers that send tools in strict mode. A hand-built descriptor whose schema `Riffer::Params` can't express exactly, such as one using `minimum`, goes to those providers with strict mode turned off. Pair the default resolver with a remote `Riffer::Tools::Runtime` that forwards each call back to the origin:

```ruby
rebuilt = Riffer::Agent.from_h(data,
  tool_runtime: MyRemoteToolRuntime.new(client: rpc_client))
```

Implement the remote runtime by subclassing `Riffer::Tools::Runtime` and overriding `#dispatch_tool_call` to forward the call over your transport, mapping any failure to `Tools::Response.error`. See [Advanced Tools](TOOL_ADVANCED.md) for the runtime API.

You own what a resolved tool does: a resolver may return real in-process classes, shells, or classes that themselves make network calls. Riffer does not require a runtime — it only ships shells by default.

## `max_steps`

Unlimited steps are `nil` at the agent level — set it with `max_steps nil`. On the wire, the serializer encodes that as **`-1`** (and decodes `-1` back to `nil`), so the hash stays portable across transports where JSON `null` is awkward — proto3, for one, can't distinguish `null` from an absent field. The `-1` is purely a wire detail: the DSL and your code only ever see `nil`, and the encode/decode handles the translation at the boundary.

- **DSL** — integer = bounded, `nil` = unlimited, omitted = `Config`'s default (16).
- **Wire** — integer = bounded, `-1` = unlimited, omitted = default (16).

A finite integer round-trips as-is; a hash missing the key falls back to the default rather than running unbounded.

## Versioning

`schema_version` is an integer (`Riffer::Agent::Serializer::SCHEMA_VERSION`). `from_h` refuses any version it doesn't recognize with `Riffer::Agent::Serializer::VersionError` (a `Riffer::ArgumentError`). A future incompatible change bumps the integer and adds a backwards-compatible decoder, giving distributed consumers a window to upgrade before the old format is dropped.

## Secrets

`model_options` **rides on the wire as plain data** — it is part of the hash and _will_ transfer. Keep sensitive values out of it; credentials live in global provider configuration and never serialize.

The hash describes the agent, not how to authenticate as one. The destination process configures the provider itself — `config.<provider>.client`, or the credentials riffer builds a default client from. Clients resolve lazily on the first LLM call, so `from_h` succeeds in a process with no provider configuration; the `generate` is what fails. See [Configuration](CONFIGURATION.md).

## What does **not** transfer

- **Guardrails and skills** are **not supported yet** — neither is serialized, so a rebuilt agent enforces no guardrails and has no skills catalog. (As a stopgap, a skills-enabled agent's `skill_activate` tool still crosses as an ordinary tool descriptor.) Both are expected to be revisited.

## Next Steps

- [Tools](TOOLS.md) - Creating tools
- [Advanced Tools](TOOL_ADVANCED.md) - Tool runtime and dispatch
- [Configuration](CONFIGURATION.md) - Global configuration
