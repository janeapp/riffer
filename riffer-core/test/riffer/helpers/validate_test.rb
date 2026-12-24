# frozen_string_literal: true

require "test_helper"

describe Riffer::Helpers::Validate do
  let(:helper) { Riffer::Helpers::Validate }

  describe "#optional_string" do
    it "passes a string through" do
      expect(helper.optional_string("key", attribute: "api_key")).must_equal "key"
    end

    it "passes nil through" do
      expect(helper.optional_string(nil, attribute: "api_key")).must_be_nil
    end

    it "raises for a non-string, naming the attribute" do
      error = expect { helper.optional_string(123, attribute: "api_key") }.must_raise Riffer::ArgumentError

      expect(error.message).must_match(/^api_key /)
    end

    it "leaves the rejected value out of the error message" do
      error = expect { helper.optional_string(:secret_value, attribute: "api_key") }.must_raise Riffer::ArgumentError

      expect(error.message).wont_include "secret_value"
    end
  end

  describe "#string_hash" do
    it "passes a hash of strings through" do
      expect(helper.string_hash({ "a" => "b" }, attribute: "provider_metadata")).must_equal({ "a" => "b" })
    end

    it "names the classes of the values it rejects" do
      error = expect { helper.string_hash({ "a" => :secret_value }, attribute: "provider_metadata") }.
        must_raise Riffer::ArgumentError

      expect(error.message).must_match(/^provider_metadata must map Strings to Strings, got .*Symbol/)
      expect(error.message).wont_include "secret_value"
    end

    it "names the class of a value that is not a hash" do
      error = expect { helper.string_hash("secret_value", attribute: "provider_metadata") }.
        must_raise Riffer::ArgumentError

      expect(error.message).must_equal "provider_metadata must map Strings to Strings, got String"
    end
  end

  describe "#model_id" do
    it "passes a provider/model id through" do
      expect(helper.model_id("openai/gpt-4", attribute: "judge_model")).must_equal "openai/gpt-4"
    end

    it "keeps slashes after the provider in the model segment" do
      expect(helper.model_id("openrouter/meta/llama", attribute: "judge_model")).must_equal "openrouter/meta/llama"
    end

    it "raises for an id without a provider segment" do
      error = expect { helper.model_id("gpt-4", attribute: "judge_model") }.must_raise Riffer::ArgumentError

      expect(error.message).must_equal "judge_model must be in \"provider/model\" form, got \"gpt-4\""
    end

    it "raises for a blank segment" do
      expect { helper.model_id("openai/ ", attribute: "judge_model") }.must_raise Riffer::ArgumentError
    end

    it "raises for a non-string" do
      expect { helper.model_id(:"openai/gpt-4", attribute: "judge_model") }.must_raise Riffer::ArgumentError
    end
  end
end
