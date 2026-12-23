# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "minitest/autorun"
require "minitest/spec"

require "riffer"
require "riffer/testing/minitest"

require "vcr"
require "webmock/minitest"

# Tracing tests assert real spans via the SDK's in-memory exporter; the
# no-OTEL CI lane excludes the gem to prove riffer's null fallback.
OTEL_SDK_AVAILABLE = begin
  require "opentelemetry-sdk"
  true
rescue LoadError
  false
end

begin
  require "dotenv"
  Dotenv.load
rescue LoadError
  nil
end

# The AWS SDK otherwise probes EC2 instance metadata for credentials and logs errors.
ENV["AWS_EC2_METADATA_DISABLED"] = "true"

# These identify the recording account (org, project and workspace ids, quota
# tiers, the Cloudflare cookie). Replay never matches or reads them.
ACCOUNT_HEADERS = /
  \A(
    set-cookie |
    openai-(organization|project) |
    anthropic-(organization|workspace)-id |
    (anthropic|x)-ratelimit-.+
  )\z
/ix

VCR.configure do |config|
  config.cassette_library_dir = File.expand_path("fixtures/vcr_cassettes", __dir__)
  config.hook_into :webmock
  config.default_cassette_options = {
    record: :new_episodes,
    match_requests_on: %i[method uri body],
  }

  config.filter_sensitive_data("<ANTHROPIC_API_KEY>") { ENV.fetch("ANTHROPIC_API_KEY", "test_api_key") }
  config.filter_sensitive_data("<AWS_BEDROCK_API_TOKEN>") { ENV.fetch("AWS_BEDROCK_API_TOKEN", "test_api_token") }
  config.filter_sensitive_data("<OPENAI_API_KEY>") { ENV.fetch("OPENAI_API_KEY", "test_api_key") }
  config.filter_sensitive_data("<AZURE_OPENAI_API_KEY>") { ENV.fetch("AZURE_OPENAI_API_KEY", "test_api_key") }
  config.filter_sensitive_data("<AZURE_OPENAI_ENDPOINT>") { ENV.fetch("AZURE_OPENAI_ENDPOINT", "https://test.openai.azure.com/") }
  config.filter_sensitive_data("<GEMINI_API_KEY>") { ENV.fetch("GEMINI_API_KEY", "test_api_key") }
  config.filter_sensitive_data("<GOOGLE_CLOUD_ACCESS_TOKEN>") do
    ENV.fetch("GOOGLE_CLOUD_ACCESS_TOKEN", "test_access_token")
  end
  config.filter_sensitive_data("<GOOGLE_CLOUD_PROJECT>") { ENV.fetch("GOOGLE_CLOUD_PROJECT", "test-project") }
  config.filter_sensitive_data("<OPENROUTER_API_KEY>") { ENV.fetch("OPENROUTER_API_KEY", "test_api_key") }

  config.before_record do |interaction|
    # A SigV4 recording carries the access key id and session token here.
    # Replay matches on method, URI and body only, so no recording needs them.
    interaction.request.headers.delete("Authorization")
    interaction.request.headers.delete("X-Amz-Security-Token")
    # Azure puts the resource name in Host; the URI already carries it as a placeholder.
    interaction.request.headers.delete("Host")
    interaction.request.headers.reject! { |name, _| name.match?(ACCOUNT_HEADERS) }
    interaction.response.headers.reject! { |name, _| name.match?(ACCOUNT_HEADERS) }
    # OpenRouter error bodies name the recording account.
    interaction.response.body = interaction.response.body.gsub(/"user_id":"user_\w+"/,
                                                               '"user_id":"<OPENROUTER_USER_ID>"',)

    # Sensitive-data placeholders make the URI unparseable, so match the host as text.
    host = interaction.request.uri[%r{\Ahttps?://([^/:]+)}, 1].to_s
    aws_host = host.match?(/\.(amazonaws\.com(\.cn)?|api\.aws)\z/)
    # A credential fetch (STS, SSO, or the link-local container and instance
    # metadata endpoints) would record the credentials themselves.
    interaction.ignore! if (aws_host && !host.start_with?("bedrock-runtime.")) || host.start_with?("169.254.")
  end
end

SKILLS_FIXTURES_PATH = File.expand_path("fixtures/skills", __dir__)
REASONING_CATALOG_PATH = File.expand_path("fixtures/catalogs/reasoning.json", __dir__)

# A test that swaps in a fresh config goes through here so the suite keeps
# failing on deprecated calls; wrap an intentional one in allow_deprecations.
def reset_riffer_config!
  config = Riffer::Config.new
  config.deprecations = :raise
  Riffer.instance_variable_set(:@config, config)
end

reset_riffer_config!

def with_env(vars)
  original = vars.keys.to_h { |key| [key, ENV.fetch(key, nil)] }
  vars.each { |key, value| ENV[key] = value }
  yield
ensure
  original.each { |key, value| ENV[key] = value }
end

def assert_round_trips(object, omitted: [])
  hash = object.to_h
  parameters = object.class.instance_method(:initialize).parameters
  keywords = parameters.filter_map { |kind, name| name if kind in :key | :keyreq }
  # A fixture that doesn't populate a newly added attribute must fail rather than skip it silently.
  missing = keywords - omitted - hash.keys

  expect(missing).must_be_empty "#{object.class}#to_h omits #{missing.inspect}; populate them in the fixture"

  reloaded = object.class.from_hash(JSON.parse(JSON.generate(hash), symbolize_names: true))

  expect(reloaded.to_h).must_equal hash
end

def install_in_memory_tracer_provider
  exporter = OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new
  provider = OpenTelemetry::SDK::Trace::TracerProvider.new
  provider.add_span_processor(OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(exporter))
  Riffer.config.tracing.backend = Riffer::Tracing::Otel.build(provider: provider)
  exporter
end

def provider_request(messages = [], model = nil, options = {}, tools: [])
  Riffer::Providers::Request.new(messages: messages, model: model, tools: tools, options: options)
end

def malformed_tool_call_history
  calls = [
    Riffer::Messages::Assistant::ToolCall.new(call_id: "c_1", name: "list_events", arguments: '{"day":'),
    Riffer::Messages::Assistant::ToolCall.new(call_id: "c_2", name: "list_events", arguments: "[1]"),
    Riffer::Messages::Assistant::ToolCall.new(call_id: "c_3", name: "list_events", arguments: '{"day":"mon"}'),
    Riffer::Messages::Assistant::ToolCall.new(call_id: "c_4", name: "list_events", arguments: '{"limit":1e400}'),
  ]
  [
    Riffer::Messages::User.new("What's on?"),
    Riffer::Messages::Assistant.new("", tool_calls: calls),
    Riffer::Messages::Tool.new("Invalid JSON in tool arguments", tool_call_id: "c_1", name: "list_events"),
    Riffer::Messages::Tool.new("Invalid tool arguments", tool_call_id: "c_2", name: "list_events"),
    Riffer::Messages::Tool.new("3 events", tool_call_id: "c_3", name: "list_events"),
    Riffer::Messages::Tool.new("No events", tool_call_id: "c_4", name: "list_events"),
  ]
end
