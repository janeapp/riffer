---
paths: ["*/lib/**/*.rb", "*/sig/**/*"]
---

# RBS Inline

Type annotations are added directly in Ruby source files using [rbs-inline](https://github.com/soutaro/rbs-inline).

## Required Header

Every `lib/**/*.rb` file in a gem starts with the two-line header `# frozen_string_literal: true` + `# rbs_inline: enabled` — rbs-inline silently skips any file missing the magic comment on line 2.

## Annotation Conventions

Use **`# @rbs`** wherever rbs-inline accepts it, and a trailing **`#:`** only where it doesn't.

**Methods** take one `# @rbs` line per parameter, in the order of the `def`, then the block, then the return. Don't mark optional parameters: rbs-inline reads that from the `def`.

```ruby
#--
# @rbs name: String
# @rbs *paths: String
# @rbs timeout: Integer?
# @rbs **options: untyped
# @rbs &block: ?(String) [self: Riffer::Params] -> void
# @rbs return: Array[String]
def load(name, *paths, timeout: nil, **options, &block)
```

An anonymous parameter drops the name (`# @rbs *: String`, `# @rbs &: () -> void`), and so does the block of a method that only `yield`s. A leading `?` makes the block optional.

**Fall back to `# @rbs METHOD-TYPE`**, with the positional parameters named, only for what the per-parameter form can't express:

```ruby
# A generic method
# @rbs [R] (untyped context) { () -> R } -> R

# A parameter starting with an underscore, which rbs-inline's `name:` form can't parse
# @rbs (Riffer::Messages::User::FilePart _file) -> Symbol

# Overloads: one annotation each. Joining them with `|` silently drops every overload after one that wraps.
# @rbs () -> Enumerator[Riffer::Messages::Base, self]
# @rbs () { (Riffer::Messages::Base) -> void } -> untyped
```

**Long annotations** wrap at 120 columns onto lines indented past the `@rbs`; a union puts each further member on its own line:

```ruby
# @rbs return: Array[Riffer::Messages::Assistant::TextPart
#    | Riffer::Messages::Assistant::ToolCall]
```

**Ivars** are declared inside the class body:

```ruby
class Riffer::Agent::Session
  # @rbs @callbacks: Array[^(Riffer::Messages::Base) -> void]   # instance ivar
end

module Riffer
  # @rbs self.@config: Riffer::Config?                          # class/module-level ivar
end
```

**Attributes, constants and assertions** take a trailing `#: Type` on the same line, since they have no `# @rbs` form. On an assignment, `#:` is a Steep _assertion_: it types the expression but does **not declare the ivar**.

```ruby
attr_reader :name #: String
DEFAULT_MAX_STEPS = 16 #: Integer
errors = [] #: Array[String]
```

## The `#--` stop directive

Place `#--` on the line immediately before a method's first `# @rbs` line, even when no comment precedes it. Without it, RDoc prints the annotations as prose in the method's rendered docs. A trailing `#:` does not need it.

## Optional-dependency types (consumer-safe signatures)

`sig/generated/` ships with the gem and is loaded by downstream projects (`rbs collection` / `rbs -r riffer`). rbs-inline copies a method's annotated types **verbatim** into the shipped sig, so **never name an optional-dependency type in a method's `# @rbs` annotations** — `Aws::*`, `Google::*`, `Async::*`, `Zeitwerk::*`, etc. A consumer who installs riffer without that gem would hit `Cannot find type`, because those providers are pluggable and the gems ship no usable RBS of their own.

**Workaround — assert the type inside the method body instead.** An inline assertion (`local = arg #: Aws::BedrockRuntime::…`) is a Steep-only hint that rbs-inline does **not** emit into the signature. Leave the SDK param/return `untyped` in the `# @rbs` line, keep every riffer/stdlib param and return typed, and recover the SDK type with a body assertion:

```ruby
#--
# @rbs response: untyped
# @rbs return: Riffer::Providers::TokenUsage?
def extract_token_usage(response)
  typed_response = response #: Aws::BedrockRuntime::Client::_ConverseResponseSuccess
  build_token_usage(typed_response.usage)   # fully type-checked against the SDK type
end

# When the return value IS the SDK object, type the return `untyped` (no body assertion needed):
#--
# @rbs params: Hash[Symbol, untyped]
# @rbs return: untyped
def execute_generate(params)
  @client.converse(**params)
end
```

`riffer-core/test/shipped_signatures_test.rb` enforces this — it fails if any optional-dependency type appears in `sig/generated/` or `sig/manual/`.

### Where stubs and stdlib deps live

Dependency signatures come from [`rbs collection`](https://github.com/ruby/gem_rbs_collection): `rbs_collection.yaml` pins the upstream repo to a commit SHA, the gem set is derived from `Gemfile.lock`, and `rbs_collection.lock.yaml` is committed (the installed `.gem_rbs_collection/` is gitignored). Steep auto-detects the config, so the `Steepfile` declares no `library` lines. Stdlib libraries that no gem in `Gemfile.lock` pulls in are hand-listed under `gems:` (`yaml`, `cgi`, `date`, `ipaddr`).

`bin/typecheck` runs `rbs collection update` before `steep check`, keeping the lock in sync with `Gemfile.lock`; CI fails on lock drift. So after a Dependabot gem bump, run `bin/typecheck` and commit the refreshed lock. To pull newer upstream stubs, bump `revision` in `rbs_collection.yaml` and run `bin/typecheck` — pinning is what makes `update` deterministic.

- `sig/_private/` — signatures that must **not** ship. RBS **skips** `_`-prefixed directories in library mode, so consumers never load them; riffer's own `steep check` does (via the `Steepfile`). Two kinds, by predictable path: external-gem signatures are named by gem at the top level — full stubs for the gems upstream has nothing for (`zeitwerk.rbs`, `opentelemetry.rbs`, `rspec.rbs`, `aws-sdk-core/*`) plus patches for gaps in the collection's stubs (`faraday.rbs`, `googleauth.rbs`); riffer's own hidden stubs mirror `lib/` under `riffer/` (e.g. `riffer/providers/amazon_bedrock.rbs` narrows the private `client` method to the SDK-typed client). A stub must be **deleted** once the collection covers that gem, or RBS raises `DuplicatedMethodDefinitionError`.
- `sig/manual/` — hand-written riffer-only signatures that are **safe to ship**, for the few things rbs-inline can't generate _at all_ (mirroring `lib/`). In practice that's `extend self` modules (`riffer/agent/run.rbs`, `riffer/helpers/call_or_value.rbs`), modeling an include applied dynamically (`riffer/tools/toolable.rbs`), and narrowing an inherited private `client` to a riffer-owned transport (`riffer/providers/gemini.rbs`). SDK-free ivars are **not** hand-written here — declare them inline with `# @rbs` (see "Annotation Conventions"). SDK-typed signatures can't ship, so they go in `_private/riffer/providers/` (a `client` narrowed to a vendor SDK client).
- `sig/manifest.yaml` — declares the **stdlib** RBS the shipped sigs reference (`uri`, `net-http`, `digest`, `ipaddr`) so `rbs -r riffer` resolves them.

## Workflow

After changing type annotations:

1. Run `bin/rbs` to regenerate `sig/generated/` files
2. Commit both the source changes and the generated `.rbs` files
3. CI checks for drift between source annotations and committed `.rbs` files

Use `bin/rbs-watch` during development to auto-regenerate on file changes.
