# frozen_string_literal: true

require "acceptance/acceptance_helper"

describe "Acceptance: usage" do
  cache_file_providers = acceptance_providers(
    except: { openrouter: "The upstream pinned for caching rejects file content parts" },
  )
  shared_system_cache_providers = acceptance_providers(
    except: {
      gemini: "Implicit caching doesn't hit a shared prefix on the next request",
      google_cloud: "Implicit caching doesn't hit a shared prefix on the next request",
      anthropic_vertex: VERTEX_PREFIX_CACHE_REASON,
    },
  )

  acceptance_providers.each do |provider_name|
    describe provider_name do
      before do
        configure_acceptance_provider(provider_name)
        Riffer.config.catalog_files = [ACCEPTANCE_CATALOG_PATH]
      end

      after do
        reset_acceptance_provider(provider_name)
        Riffer.config.catalog_files = []
      end

      let(:provider) { Riffer::Providers::Repository.find(provider_name).new }
      let(:model) { acceptance_setting(provider_name, :model) }
      let(:cassette_prefix) { "usage/#{provider_name}" }
      let(:caching) { acceptance_setting(provider_name, :cache_options) }

      # The catalog's prices per million tokens, applied by hand so the check
      # doesn't reuse riffer's own formula.
      def expected_cost(usage)
        rates = Riffer.config.catalog.rates_for(catalog_key)
        cached = usage.cache_read_tokens.to_i
        written = usage.cache_write_tokens.to_i
        uncached = (usage.input_tokens - cached - written) * rates.input
        cache_cost = (cached * rates.cache_read) + (written * (rates.cache_write || rates.input))
        (uncached + cache_cost + (usage.output_tokens * rates.output)) / 1_000_000
      end

      let(:catalog_key) { acceptance_model_id(provider_name) }

      ACCEPTANCE_MODES.each do |mode|
        it "reports input and output tokens (#{mode})" do
          message = acceptance_cassette("#{cassette_prefix}/tokens_#{mode}") do
            call_provider(provider, mode, prompt: "Count from 1 to 40, separated by commas.", model: model)
          end

          expect(message.token_usage.input_tokens).must_be :>, 0
          expect(message.token_usage.output_tokens).must_be :>, 0
          expect(message.token_usage.cost).must_be_within_delta expected_cost(message.token_usage), 1e-12
        end

        it "reports cached input tokens on a repeated prompt (#{mode})" do
          rules = (1..400).map { |n| "Rule #{n}: staff member #{n} opens the clinic on day #{n % 7}." }.join("\n")
          system = "You answer questions about this handbook.\n\n#{rules}"
          prompt = "Who opens on day 3? Name one."
          messages = acceptance_cassette("#{cassette_prefix}/cache_#{mode}") do
            Array.new(2) { call_provider(provider, mode, system: system, prompt: prompt, model: model, **caching) }
          end

          # Caching is best-effort: a warm cache can hit on the first call.
          cached = messages.max_by { |message| message.token_usage.cache_read_tokens.to_i }.token_usage

          expect(cached.cache_read_tokens.to_i).must_be :>, 0
          expect(cached.cost).must_be_within_delta expected_cost(cached), 1e-12
        end

        # The second request shares only the system prompt with the first, so it
        # reads from cache only if the first wrote an entry at the system prompt's end.
        # Each mode gets its own handbook so one mode's entries can't serve the other.
        if shared_system_cache_providers.include?(provider_name)
          it "reads a shared system prompt from cache when the question changes (#{mode})" do
            rules = (1..400).map { |n| "Rule #{n}: staff member #{n} closes the #{mode} clinic on day #{n % 7}." }
            system = "You answer questions about this handbook.\n\n#{rules.join("\n")}"
            prompts = ["Who closes on day 2? Name one.", "Who closes on day 5? Name one."]
            messages = acceptance_cassette("#{cassette_prefix}/cache_shared_system_#{mode}") do
              prompts.map do |prompt|
                call_provider(provider, mode, system: system, prompt: prompt, model: model, **caching)
              end
            end

            expect(messages.last.token_usage.cache_read_tokens.to_i).must_be :>, 0
          end
        end

        next unless cache_file_providers.include?(provider_name)

        # With no system prompt, the cache can only hit if the cached prefix
        # covers the file on the user message.
        it "reports cached input tokens on a repeated prompt with a file (#{mode})" do
          rules = (1..400).map { |n| "Rule #{n}: staff member #{n} opens the clinic on day #{n % 7}." }.join("\n")
          handbook = Riffer::Messages::User::FilePart.new(bytes: rules, media_type: "text/plain")
          prompt = "This file is the clinic handbook. Who opens on day 3? Name one."
          messages = acceptance_cassette("#{cassette_prefix}/cache_file_#{mode}") do
            Array.new(2) { call_provider(provider, mode, prompt: prompt, files: [handbook], model: model, **caching) }
          end

          # Caching is best-effort: a warm cache can hit on the first call.
          cached = messages.max_by { |message| message.token_usage.cache_read_tokens.to_i }.token_usage

          expect(cached.cache_read_tokens.to_i).must_be :>, 0
          expect(cached.cost).must_be_within_delta expected_cost(cached), 1e-12
        end
      end

      it "streams one TokenUsageDone for the response" do
        events = acceptance_cassette("#{cassette_prefix}/tokens_stream") do
          provider.stream_text(prompt: "Count from 1 to 40, separated by commas.", model: model).to_a
        end

        expect(events.grep(Riffer::StreamEvents::TokenUsageDone).size).must_equal 1
      end

      it "adds up usage across an Agent run" do
        weather_tool = acceptance_weather_tool
        agent = Class.new(Riffer::Agent) do
          model acceptance_model_id(provider_name)
          uses_tools [weather_tool]
        end.new

        response = acceptance_cassette("#{cassette_prefix}/agent") do
          agent.generate("What is the weather in Toronto?")
        end
        per_step = response.messages.grep(Riffer::Messages::Assistant).map(&:token_usage)

        expect(response.steps).must_equal per_step.size
        expect(response.token_usage.input_tokens).must_equal per_step.sum(&:input_tokens)
        expect(response.token_usage.output_tokens).must_equal per_step.sum(&:output_tokens)
        expect(response.token_usage.cost).must_be_within_delta per_step.sum(&:cost), 1e-12
      end
    end
  end
end
