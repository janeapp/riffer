# frozen_string_literal: true

require "test_helper"

describe Riffer::Tools::Response do
  describe ".success" do
    it "creates a successful response" do
      response = Riffer::Tools::Response.success("result")

      expect(response.success?).must_equal true
    end

    it "sets the content" do
      response = Riffer::Tools::Response.success("result")

      expect(response.content).must_equal "result"
    end

    it "converts result to string with text format" do
      response = Riffer::Tools::Response.success(123)

      expect(response.content).must_equal "123"
    end

    it "defaults to text format" do
      response = Riffer::Tools::Response.success({ name: "Alice" })

      expect(response.content).must_include "Alice"
    end

    it "converts to JSON with json format" do
      response = Riffer::Tools::Response.success({ name: "Alice", age: 30 }, format: :json)

      expect(response.content).must_equal '{"name":"Alice","age":30}'
    end

    it "converts nested structures to JSON" do
      response = Riffer::Tools::Response.success({ user: { name: "Bob" }, items: [1, 2, 3] }, format: :json)

      expect(response.content).must_equal '{"user":{"name":"Bob"},"items":[1,2,3]}'
    end

    it "converts arrays to JSON" do
      response = Riffer::Tools::Response.success([1, 2, 3], format: :json)

      expect(response.content).must_equal "[1,2,3]"
    end

    it "raises for invalid format" do
      error = expect do
        Riffer::Tools::Response.success("result", format: :xml)
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/Invalid format/)
    end

    it "has no error_message" do
      response = Riffer::Tools::Response.success("result")

      expect(response.error_message).must_be_nil
    end

    it "has no error_type" do
      response = Riffer::Tools::Response.success("result")

      expect(response.error_type).must_be_nil
    end

    it "is not an error" do
      response = Riffer::Tools::Response.success("result")

      expect(response.error?).must_equal false
    end
  end

  describe ".text" do
    it "creates a success response with text format" do
      response = Riffer::Tools::Response.text("hello")

      expect(response.success?).must_equal true
      expect(response.content).must_equal "hello"
    end

    it "converts to string" do
      response = Riffer::Tools::Response.text(123)

      expect(response.content).must_equal "123"
    end
  end

  describe ".json" do
    it "creates a success response with JSON format" do
      response = Riffer::Tools::Response.json({ name: "Alice" })

      expect(response.success?).must_equal true
      expect(response.content).must_equal '{"name":"Alice"}'
    end

    it "converts arrays to JSON" do
      response = Riffer::Tools::Response.json([1, 2, 3])

      expect(response.content).must_equal "[1,2,3]"
    end
  end

  describe ".error" do
    it "creates an error response" do
      response = Riffer::Tools::Response.error("something failed")

      expect(response.error?).must_equal true
    end

    it "is not successful" do
      response = Riffer::Tools::Response.error("something failed")

      expect(response.success?).must_equal false
    end

    it "sets the content to the message" do
      response = Riffer::Tools::Response.error("something failed")

      expect(response.content).must_equal "something failed"
    end

    it "sets the error_message" do
      response = Riffer::Tools::Response.error("something failed")

      expect(response.error_message).must_equal "something failed"
    end

    it "defaults error_type to execution_error" do
      response = Riffer::Tools::Response.error("something failed")

      expect(response.error_type).must_equal :execution_error
    end

    it "accepts any symbol as error_type" do
      response = Riffer::Tools::Response.error("failed", type: :custom_error)

      expect(response.error_type).must_equal :custom_error
    end

    it "defaults exception to nil" do
      response = Riffer::Tools::Response.error("failed")

      expect(response.exception).must_be_nil
    end

    it "carries a supplied exception" do
      boom = RuntimeError.new("boom")
      response = Riffer::Tools::Response.error("failed", exception: boom)

      expect(response.exception).must_be_same_as boom
    end

    it "loads no tools" do
      expect(Riffer::Tools::Response.error("failed").loaded_tools).must_equal []
    end
  end

  describe ".load_tools" do
    let(:tool_class) { stub_tool("LoadableTool") { description "Loadable" } }

    it "is a success carrying the loaded tools and no text" do
      response = Riffer::Tools::Response.load_tools([tool_class])

      expect([response.success?, response.content, response.loaded_tools]).must_equal [true, "", [tool_class]]
    end

    it "accepts an empty list" do
      expect(Riffer::Tools::Response.load_tools([]).loaded_tools).must_equal []
    end

    it "is empty on a text response" do
      expect(Riffer::Tools::Response.text("hi").loaded_tools).must_equal []
    end
  end

  describe "#to_h" do
    it "returns hash with content for success" do
      response = Riffer::Tools::Response.success("result")

      expect(response.to_h[:content]).must_equal "result"
    end

    it "returns hash with nil error for success" do
      response = Riffer::Tools::Response.success("result")

      expect(response.to_h[:error]).must_be_nil
    end

    it "returns hash with nil error_type for success" do
      response = Riffer::Tools::Response.success("result")

      expect(response.to_h[:error_type]).must_be_nil
    end

    it "returns hash with content for error" do
      response = Riffer::Tools::Response.error("failed")

      expect(response.to_h[:content]).must_equal "failed"
    end

    it "returns hash with error message for error" do
      response = Riffer::Tools::Response.error("failed")

      expect(response.to_h[:error]).must_equal "failed"
    end

    it "returns hash with error_type for error" do
      response = Riffer::Tools::Response.error("failed", type: :validation_error)

      expect(response.to_h[:error_type]).must_equal :validation_error
    end

    it "omits the exception" do
      response = Riffer::Tools::Response.error("failed", exception: RuntimeError.new("boom"))

      expect(response.to_h.keys).must_equal %i[content error error_type]
    end
  end

  describe "a hash passed without braces" do
    let(:usage) { Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50) }

    it "is the result, separate from token_usage" do
      response = Riffer::Tools::Response.json(name: "Alice", token_usage: usage)

      expect([response.content, response.token_usage]).must_equal ['{"name":"Alice"}', usage]
    end

    it "is the result for text" do
      expect(Riffer::Tools::Response.text(name: "Alice").content).must_equal({ name: "Alice" }.to_s)
    end

    it "leaves an empty hash and nil as results" do
      contents = [{}, nil].map { |result| Riffer::Tools::Response.json(result).content }

      expect(contents).must_equal ["{}", "null"]
    end

    it "still raises without a result or with an unknown keyword beside one" do
      expect { Riffer::Tools::Response.json }.must_raise Riffer::ArgumentError
      expect { Riffer::Tools::Response.json({ name: "Alice" }, usage: usage) }.must_raise Riffer::ArgumentError
    end
  end

  describe "#token_usage" do
    let(:usage) { Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50) }

    it "defaults to nil" do
      expect(Riffer::Tools::Response.text("result").token_usage).must_be_nil
    end

    it "is accepted by every constructor" do
      responses = [
        Riffer::Tools::Response.success("result", token_usage: usage),
        Riffer::Tools::Response.text("result", token_usage: usage),
        Riffer::Tools::Response.json({ name: "Alice" }, token_usage: usage),
        Riffer::Tools::Response.load_tools([], token_usage: usage),
        Riffer::Tools::Response.error("failed", token_usage: usage),
      ]

      expect(responses.map(&:token_usage)).must_equal [usage] * 5
    end

    it "raises Riffer::ArgumentError when it isn't a TokenUsage" do
      expect { Riffer::Tools::Response.text("result", token_usage: { input_tokens: 100, output_tokens: 50 }) }.
        must_raise Riffer::ArgumentError
    end
  end

  describe "VALID_FORMATS" do
    it "includes text" do
      expect(Riffer::Tools::Response::VALID_FORMATS).must_include :text
    end

    it "includes json" do
      expect(Riffer::Tools::Response::VALID_FORMATS).must_include :json
    end
  end
end
