# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers do
  describe "AzureOpenAI" do
    it "reports a deprecation when referenced" do
      error = expect { Riffer::Providers::AzureOpenAI }.must_raise Riffer::DeprecationError

      expect(error.message).must_include "[azure_openai_class] Riffer::Providers::AzureOpenAI is deprecated"
    end

    it "resolves to the Azure provider" do
      expect(allow_deprecations { Riffer::Providers::AzureOpenAI }).must_be_same_as Riffer::Providers::Azure
    end
  end

  it "raises NameError for other missing constants" do
    expect { Riffer::Providers.const_get(:NoSuchProvider) }.must_raise NameError
  end
end
