# frozen_string_literal: true

require "acceptance/acceptance_helper"

describe "Acceptance: response model" do
  before do
    skip "opentelemetry is not bundled" unless OTEL_SDK_AVAILABLE
    Riffer.config.tracing.enabled = true
    @exporter = install_in_memory_tracer_provider
  end

  after do
    Riffer.config.tracing.enabled = true
    Riffer.config.tracing.backend = nil
  end

  acceptance_providers.each do |provider_name|
    describe provider_name do
      before { configure_acceptance_provider(provider_name) }
      after { reset_acceptance_provider(provider_name) }

      let(:provider) { Riffer::Providers::Repository.find(provider_name).new }
      let(:model) { acceptance_setting(provider_name, :model) }

      ACCEPTANCE_MODES.each do |mode|
        it "stamps the model the response reports on the chat span (#{mode})" do
          # The finish reason recordings already carry each provider's response, so they're replayed here.
          acceptance_cassette("finish_reasons/#{provider_name}/stop_#{mode}") do
            call_provider(provider, mode, prompt: "Reply with the word pong and nothing else.", model: model)
          end
          chat_span = @exporter.finished_spans.find { |span| span.name.start_with?("chat") }
          expected = { "gen_ai.response.model" => acceptance_setting(provider_name, :response_model) }.compact

          expect(chat_span.attributes.slice("gen_ai.response.model")).must_equal expected
        end
      end
    end
  end
end
