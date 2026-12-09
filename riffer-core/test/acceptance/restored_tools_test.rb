# frozen_string_literal: true

require "acceptance/acceptance_helper"

describe "Acceptance: restored tools" do
  acceptance_providers.each do |provider_name|
    describe provider_name do
      before { configure_acceptance_provider(provider_name) }
      after { reset_acceptance_provider(provider_name) }

      let(:provider) { Riffer::Providers::Repository.find(provider_name).new }
      let(:model) { acceptance_setting(provider_name, :model) }
      let(:cassette_prefix) { "restored_tools/#{provider_name}" }
      let(:prompt) { "Find at most 3 records about unpaid invoices." }

      let(:search_tool) do
        stub_tool("SearchRecords") do
          description "Search the user's records"
          params do
            required :query, :string, description: "What to search for"
            optional :limit, :integer, description: "The most records to return"
          end
        end
      end

      let(:agent_hash) do
        tool = search_tool
        model_id = acceptance_model_id(provider_name)
        Class.new(Riffer::Agent) do
          model model_id
          uses_tools [tool]
        end.new.to_h
      end

      # Hand-built, with a keyword Riffer::Params can't express.
      let(:raw_descriptor) do
        {
          name: "search_records",
          description: "Search the user's records",
          parameters_schema: {
            type: "object",
            properties: {
              query: { type: "string", description: "What to search for" },
              limit: { type: "integer", minimum: 1, description: "The most records to return" },
            },
            required: ["query"],
          },
        }
      end

      def restored_tools(hash)
        Riffer::Agent.from_h(hash).tools
      end

      ACCEPTANCE_MODES.each do |mode|
        it "calls a tool restored from a saved agent (#{mode})" do
          tools = restored_tools(agent_hash)
          message = acceptance_cassette("#{cassette_prefix}/saved_agent_#{mode}") do
            call_provider(provider, mode, prompt: prompt, model: model, tools: tools)
          end
          tool_call = message.tool_calls.first
          arguments = JSON.parse(tool_call.arguments)

          expect(tool_call.name).must_equal "search_records"
          expect(arguments["query"]).must_match(/invoice/i)
          expect(arguments["limit"]).must_equal 3
        end

        it "calls a tool restored from a raw JSON schema (#{mode})" do
          tools = restored_tools(agent_hash.merge(tools: [raw_descriptor]))
          message = acceptance_cassette("#{cassette_prefix}/raw_schema_#{mode}") do
            call_provider(provider, mode, prompt: prompt, model: model, tools: tools)
          end
          tool_call = message.tool_calls.first
          arguments = JSON.parse(tool_call.arguments)

          expect(tool_call.name).must_equal "search_records"
          expect(arguments["query"]).must_match(/invoice/i)
          expect(arguments["limit"]).must_equal 3
        end
      end
    end
  end
end
