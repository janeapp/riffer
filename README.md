# Riffer

The all-in-one Ruby framework for building AI-powered applications and agents.

[![Gem Version](https://badge.fury.io/rb/riffer.svg)](https://badge.fury.io/rb/riffer)

## Requirements

- Ruby 3.3, 3.4, or 4.0

## Installation

Install the released gem:

```bash
gem install riffer
```

Or add to your application's Gemfile:

```ruby
gem 'riffer'
```

## Quick Start

```ruby
require 'riffer'

# Configure your provider
Riffer.configure do |config|
  config.openai.api_key = ENV['OPENAI_API_KEY']
end

# Define an agent
class EchoAgent < Riffer::Agent
  model 'openai/gpt-5-mini'
  instructions 'You are an assistant that repeats what the user says.'
end

# Use the agent
agent = EchoAgent.new
puts agent.generate('Hello world')
```

## Documentation

Comprehensive guides live at [riffer.ai](https://riffer.ai):

- [Overview](https://riffer.ai/guides/overview/) - Core concepts and architecture
- [Getting Started](https://riffer.ai/guides/getting-started/) - Installation and first steps
- [Agents](https://riffer.ai/guides/agents/) - Defining and configuring agents
- [Agent Lifecycle](https://riffer.ai/guides/agent-lifecycle/) - Generate, stream, and responses
- [Agent Loop](https://riffer.ai/guides/agent-loop/) - Tool execution flow and stopping
- [Tools](https://riffer.ai/guides/tools/) - Creating tools for agents
- [Advanced Tools](https://riffer.ai/guides/advanced-tools/) - Timeouts, runtime, and registration
- [Messages](https://riffer.ai/guides/messages/) - Message types and formats
- [Stream Events](https://riffer.ai/guides/stream-events/) - Streaming responses
- [Configuration](https://riffer.ai/guides/configuration/) - Framework configuration
- [Guardrails](https://riffer.ai/guides/guardrails/) - Input/output validation
- [Skills](https://riffer.ai/guides/skills/) - Packaged agent capabilities
- [Serialization](https://riffer.ai/guides/serialization/) - Persisting and transferring agent definitions
- [Tracing](https://riffer.ai/guides/tracing/) - OpenTelemetry span contract and host wiring
- [Stability](https://riffer.ai/guides/stability/) - What's safe to depend on and how upgrades work
- [Providers](https://riffer.ai/guides/providers/overview/) - LLM provider adapters
- [Evals](https://riffer.ai/guides/evals/) - Evaluating agent quality with the `riffer-evals` add-on

The guide sources are in the [docs](docs/) directory.

Preview the site locally with:

```bash
bin/rake docs:serve
```

Then open <http://localhost:8000>. The site uses root-absolute paths, so it must be served over HTTP — opening `_site/index.html` via `file://` won't work.

## Development

After checking out the repo, run:

```bash
bin/setup
```

Common workflows are wrapped in `bin/`. Each is a thin `exec bundle exec …` script — use them
instead of typing `bundle exec` yourself:

| Command         | Description                                |
| --------------- | ------------------------------------------ |
| `bin/rake`      | Default task: test + rubocop + steep:check |
| `bin/test`      | Run tests                                  |
| `bin/lint`      | Check code style (pass `-a` to auto-fix)   |
| `bin/typecheck` | Run Steep type checker                     |
| `bin/rbs`       | Generate RBS type signatures               |
| `bin/rbs-watch` | Watch and regenerate RBS files             |
| `bin/docs`      | Build the docs site                        |
| `bin/build`     | Build the gem package                      |
| `bin/console`   | Interactive console                        |

`bin/rake <task>` is the escape hatch for any rake task without a named wrapper (e.g.
`bin/rake test:slow`, `bin/rake release`).

### Recording VCR Cassettes

Integration tests use [VCR](https://github.com/vcr/vcr) to record and replay HTTP interactions. When adding new tests that hit provider APIs, you need to record cassettes with real API keys.

Create a `.env` file in the project root (it is gitignored):

```bash
OPENAI_API_KEY=sk-...
ANTHROPIC_API_KEY=sk-ant-...
AWS_BEDROCK_API_TOKEN=...
GEMINI_API_KEY=...
GOOGLE_CLOUD_PROJECT=my-project
```

The test helper loads this file automatically via `dotenv`. Then run the specific tests that need new cassettes:

```bash
bin/test riffer-core/test/riffer/providers/open_ai_test.rb
bin/test riffer-core/test/riffer/providers/anthropic_test.rb
bin/test riffer-core/test/riffer/providers/amazon_bedrock_test.rb
GOOGLE_CLOUD_ACCESS_TOKEN=$(gcloud auth application-default print-access-token) \
  bin/test riffer-core/test/riffer/providers/anthropic_vertex_test.rb
```

Google Cloud tests take a short-lived access token rather than a key, so pass it on the command line instead of storing it in `.env`.

#### Acceptance tests

`riffer-core/test/acceptance/` runs every riffer feature against each provider it lists, one file per feature. Its cassettes live under `riffer-core/test/fixtures/vcr_cassettes/acceptance/` and only replay. To record, set `RIFFER_RECORD` to a VCR record mode: `once` records missing cassettes, `all` re-records every cassette the run touches. Narrow the run to one provider with `-n`:

```bash
RIFFER_RECORD=once bin/test riffer-core/test/acceptance/tool_calling_test.rb -n "/::gemini/"
GOOGLE_CLOUD_ACCESS_TOKEN=$(gcloud auth application-default print-access-token) \
  RIFFER_RECORD=once bin/test riffer-core/test/acceptance/tool_calling_test.rb -n "/::google_cloud/"
eval "$(aws configure export-credentials --profile your-profile --format env)" && \
  RIFFER_RECORD=once bin/test riffer-core/test/acceptance/tool_calling_test.rb -n "/::amazon_bedrock/"
```

Bedrock records with the AWS credentials in the environment when `AWS_ACCESS_KEY_ID` is set, and with `AWS_BEDROCK_API_TOKEN` otherwise. Export a profile's credentials as above instead of setting `AWS_PROFILE`, so the SDK doesn't fetch them over HTTP during a test.

A test that fails while recording leaves a partial cassette behind; delete it before recording again.

To add a [Tier 1](https://riffer.ai/guides/stability/#tier-1) provider, add its entry to `ACCEPTANCE_PROVIDERS` in `riffer-core/test/acceptance/acceptance_helper.rb`, including the reasoning levels its model accepts, and its model's pricing to `riffer-core/test/acceptance/fixtures/catalog.json`. Every feature file then runs against it. A feature the provider can't support excludes it with a reason: `acceptance_providers(except: { amazon_bedrock: "Converse has no web search tool" })`.

VCR records the HTTP interactions to `riffer-core/test/fixtures/vcr_cassettes/` on the first run. Subsequent runs replay from the cassettes without hitting the API. API keys are automatically filtered from recorded cassettes.

### Adding a Compatible Provider

A vendor that takes a bearer key and says it supports the OpenAI Responses, OpenAI Chat Completions or Anthropic Messages API needs only a small class in `riffer-core/lib/riffer/providers/`. Subclass that API's base class and include `CompatibleProvider`:

```ruby
# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Acme < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::CompatibleProvider

  private

  # @rbs return: Symbol
  def provider_key
    :acme
  end

  # @rbs return: String
  def label
    "Acme"
  end

  # @rbs return: String
  def default_base_url
    "https://api.acme.example/v1"
  end
end
```

Then register the key in two places:

- `riffer-core/lib/riffer/providers/repository.rb`: add `acme: -> { Riffer::Providers::Acme }` to `REPO`, for the `acme/…` model prefix.
- `riffer-core/lib/riffer/config.rb`: add an `acme` reader and set it to `CompatibleProvider.new` in `initialize`, for `config.acme.api_key`, `.base_url` and `.client`.

The API key also comes from `ACME_API_KEY`; override `api_key_env` if the vendor's docs use another name. `riffer-core/test/riffer/providers/compatible_provider_test.rb` runs against every such provider in `REPO` using canned responses, so it needs no API key or cassettes. Give the provider its own test file only for what it overrides.

## Contributing

1. Fork the repository and create your branch: `git checkout -b feature/foo`
2. Run tests and linters locally: `bin/rake`
3. Submit a pull request with a clear description of the change

Please follow the [Code of Conduct](https://github.com/janeapp/riffer/blob/main/CODE_OF_CONDUCT.md).

## Changelog

All notable changes to this project are documented in [riffer-core/CHANGELOG.md](riffer-core/CHANGELOG.md). Breaking releases come with an upgrade guide in [UPGRADING.md](UPGRADING.md).

## License

Licensed under the MIT License. See `LICENSE.txt` for details.
