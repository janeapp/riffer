# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::Azure do
  let(:api_key) { "test_api_key" }
  let(:endpoint) { "https://test.openai.azure.com/" }

  before do
    Riffer.config.azure.api_key = api_key
    Riffer.config.azure.endpoint = endpoint
  end

  after do
    Riffer.config.azure.api_key = nil
    Riffer.config.azure.endpoint = nil
    Riffer.config.azure.client = nil
  end

  describe ".semconv_provider_name" do
    it "returns the semconv well-known value" do
      expect(Riffer::Providers::Azure.semconv_provider_name).must_equal "azure.ai.openai"
    end
  end

  describe "#initialize" do
    it "creates the provider" do
      provider = Riffer::Providers::Azure.new

      expect(provider).must_be_instance_of Riffer::Providers::Azure
    end

    it "is a subclass of OpenAI provider" do
      provider = Riffer::Providers::Azure.new

      expect(provider).must_be_kind_of Riffer::Providers::OpenAI
    end

    it "raises on unknown constructor options" do
      expect { Riffer::Providers::Azure.new(base_url: endpoint) }.must_raise ArgumentError
    end
  end

  describe "constructor arguments" do
    it "uses a client passed in over a configured one" do
      Riffer.config.azure.client = Object.new
      client = Object.new

      expect(Riffer::Providers::Azure.new(client: client).send(:client)).must_be_same_as client
    end
  end

  describe "client resolution" do
    it "ignores a client configured for the plain OpenAI provider" do
      Riffer.config.openai.client = Object.new

      expect(Riffer::Providers::Azure.new.send(:client)).must_be_instance_of Riffer::Providers::Azure::Client
    ensure
      Riffer.config.openai.client = nil
    end

    it "ignores credentials configured for the plain OpenAI provider" do
      Riffer.config.openai.base_url = "https://gateway.example/v1"
      stub = stub_request(:post, "#{endpoint.chomp('/')}/responses").
        with(headers: { "Authorization" => "Bearer #{api_key}" }).
        to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: '{"status":"completed"}')

      Riffer::Providers::Azure.new.generate_text(prompt: "Hi", model: "gpt-5-mini")

      assert_requested stub
    ensure
      Riffer.config.openai.base_url = nil
    end

    it "memoizes the client it builds" do
      provider = Riffer::Providers::Azure.new

      expect(provider.send(:client)).must_be_same_as provider.send(:client)
    end

    it "reads its endpoint from the environment" do
      Riffer.config.azure.endpoint = nil
      stub = stub_request(:post, "https://env.openai.azure.com/openai/v1/responses").to_return(status: 200, body: "{}")

      with_env("AZURE_OPENAI_ENDPOINT" => "https://env.openai.azure.com/openai/v1") do
        Riffer::Providers::Azure.new.generate_text(prompt: "Hi", model: "gpt-5-mini")
      end

      assert_requested stub
    end

    it "raises without an endpoint" do
      Riffer.config.azure.endpoint = nil

      with_env("AZURE_OPENAI_ENDPOINT" => nil) do
        error = expect { Riffer::Providers::Azure.new.send(:client) }.must_raise Riffer::ArgumentError
        expect(error.message).must_include "AZURE_OPENAI_ENDPOINT"
      end
    end

    # Shaped like the openai gem's OpenAI::Client; the gem isn't a test dependency.
    it "raises a migration error naming its own client for an openai gem client" do
      Riffer.config.azure.client = Struct.new(:responses).new(nil)

      error = expect { Riffer::Providers::Azure.new.send(:client) }.must_raise Riffer::ArgumentError
      expect(error.message).must_include "Riffer::Providers::Azure::Client"
    end
  end

  describe "tags" do
    it "inherits the OpenAI mapping: tags to metadata and user_id to safety_identifier" do
      provider = Riffer::Providers::Azure.new
      messages = [Riffer::Messages::User.new("Hello")]
      params = provider.send(
        :build_request_params,
        provider_request(
          messages,
          "gpt-5-mini",
          { tags: { "team" => "growth", "user_id" => "u_1" } },
        ),
      )

      expect(
        [params[:metadata],
         params[:safety_identifier],],
      ).must_equal([{ "team" => "growth", "user_id" => "u_1" }, "u_1"])
    end
  end

  describe "reasoning level" do
    let(:provider) { Riffer::Providers::Azure.new }

    it "inherits the OpenAI mapping" do
      expect(provider.send(:default_reasoning_options, :off)).must_equal({ reasoning: "none" })
    end
  end
end
