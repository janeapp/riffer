# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::Repository do
  describe ".find" do
    it "returns the OpenAI provider class for :openai symbol" do
      result = Riffer::Providers::Repository.find(:openai)

      expect(result).must_equal Riffer::Providers::OpenAI
    end

    it "returns the OpenAI provider class for 'openai' string" do
      result = Riffer::Providers::Repository.find("openai")

      expect(result).must_equal Riffer::Providers::OpenAI
    end

    it "returns the AmazonBedrock provider class for :amazon_bedrock symbol" do
      result = Riffer::Providers::Repository.find(:amazon_bedrock)

      expect(result).must_equal Riffer::Providers::AmazonBedrock
    end

    it "returns the AmazonBedrock provider class for 'amazon_bedrock' string" do
      result = Riffer::Providers::Repository.find("amazon_bedrock")

      expect(result).must_equal Riffer::Providers::AmazonBedrock
    end

    it "returns the OpenRouter provider class for :openrouter symbol" do
      expect(Riffer::Providers::Repository.find(:openrouter)).must_equal Riffer::Providers::OpenRouter
    end

    it "returns the OpenRouter provider class for 'openrouter' string" do
      expect(Riffer::Providers::Repository.find("openrouter")).must_equal Riffer::Providers::OpenRouter
    end

    it "returns the AnthropicVertex provider class for :anthropic_vertex symbol" do
      expect(Riffer::Providers::Repository.find(:anthropic_vertex)).must_equal Riffer::Providers::AnthropicVertex
    end

    it "returns the GoogleCloud provider class for :google_cloud symbol" do
      expect(Riffer::Providers::Repository.find(:google_cloud)).must_equal Riffer::Providers::GoogleCloud
    end

    it "returns the Mock provider class for :mock symbol" do
      expect(Riffer::Providers::Repository.find(:mock)).must_equal Riffer::Providers::Mock
    end

    it "returns the Mock provider class for 'mock' string" do
      expect(Riffer::Providers::Repository.find("mock")).must_equal Riffer::Providers::Mock
    end

    it "returns the Azure provider class for :azure symbol" do
      expect(Riffer::Providers::Repository.find(:azure)).must_equal Riffer::Providers::Azure
    end

    it "reports a deprecation for azure_openai" do
      error = expect { Riffer::Providers::Repository.find("azure_openai") }.must_raise Riffer::DeprecationError

      expect(error.message).must_include "[azure_openai_prefix] The azure_openai provider identifier is deprecated"
    end

    it "returns the Azure provider class for azure_openai" do
      result = allow_deprecations { Riffer::Providers::Repository.find("azure_openai") }

      expect(result).must_equal Riffer::Providers::Azure
    end

    it "returns nil for unknown identifiers" do
      expect(Riffer::Providers::Repository.find(:missing)).must_be_nil
    end

    it "raises NoMethodError when identifier is nil" do
      expect { Riffer::Providers::Repository.find(nil) }.must_raise(NoMethodError)
    end
  end

  describe ".key_for" do
    it "returns the registry symbol for a registered provider class" do
      expect(Riffer::Providers::Repository.key_for(Riffer::Providers::OpenAI)).must_equal :openai
    end

    it "distinguishes providers that share a wire format" do
      expect(Riffer::Providers::Repository.key_for(Riffer::Providers::Azure)).must_equal :azure
    end

    it "returns nil for an unregistered class" do
      expect(Riffer::Providers::Repository.key_for(String)).must_be_nil
    end
  end

  describe ".register" do
    after do
      %i[jane openai azure_openai].each { |id| Riffer::Providers::Repository.unregister(id) }
    end

    it "resolves a registered custom provider via find" do
      custom = Class.new(Riffer::Providers::Base)
      Riffer::Providers::Repository.register(:jane) { custom }

      expect(Riffer::Providers::Repository.find(:jane)).must_equal custom
    end

    it "resolves a registered custom provider from a string identifier" do
      custom = Class.new(Riffer::Providers::Base)
      Riffer::Providers::Repository.register(:jane) { custom }

      expect(Riffer::Providers::Repository.find("jane")).must_equal custom
    end

    it "takes precedence over a built-in sharing the identifier" do
      custom = Class.new(Riffer::Providers::Base)
      Riffer::Providers::Repository.register(:openai) { custom }

      expect(Riffer::Providers::Repository.find(:openai)).must_equal custom
    end

    it "finds a custom provider registered as azure_openai without a deprecation" do
      custom = Class.new(Riffer::Providers::Base)
      Riffer::Providers::Repository.register(:azure_openai) { custom }

      expect(Riffer::Providers::Repository.find(:azure_openai)).must_equal custom
    end

    it "replaces the previous factory when re-registering the same identifier" do
      first = Class.new(Riffer::Providers::Base)
      second = Class.new(Riffer::Providers::Base)
      Riffer::Providers::Repository.register(:jane) { first }
      Riffer::Providers::Repository.register(:jane) { second }

      expect(Riffer::Providers::Repository.find(:jane)).must_equal second
    end

    it "makes key_for return the registered identifier" do
      custom = Class.new(Riffer::Providers::Base)
      Riffer::Providers::Repository.register(:jane) { custom }

      expect(Riffer::Providers::Repository.key_for(custom)).must_equal :jane
    end

    it "does not add custom registrations to the built-in REPO" do
      custom = Class.new(Riffer::Providers::Base)
      Riffer::Providers::Repository.register(:jane) { custom }

      expect(Riffer::Providers::Repository::REPO).wont_include(:jane)
    end
  end

  describe ".unregister" do
    it "removes a custom registration" do
      custom = Class.new(Riffer::Providers::Base)
      Riffer::Providers::Repository.register(:jane) { custom }
      Riffer::Providers::Repository.unregister(:jane)

      expect(Riffer::Providers::Repository.find(:jane)).must_be_nil
    end

    it "restores the built-in shadowed by a custom registration" do
      custom = Class.new(Riffer::Providers::Base)
      Riffer::Providers::Repository.register(:openai) { custom }
      Riffer::Providers::Repository.unregister(:openai)

      expect(Riffer::Providers::Repository.find(:openai)).must_equal Riffer::Providers::OpenAI
    end

    it "does not raise when the identifier is not registered" do
      expect(Riffer::Providers::Repository.unregister(:never_registered)).must_be_nil
    end
  end
end
