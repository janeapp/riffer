# frozen_string_literal: true

require "test_helper"

describe Riffer::Agent::StructuredOutput do
  let(:sentiment_params) do
    params = Riffer::Params.new
    params.required(:sentiment, :string)
    params
  end

  let(:sentiment_score_params) do
    params = Riffer::Params.new
    params.required(:sentiment, :string)
    params.required(:score, :number)
    params
  end

  describe "#prompted?" do
    it "is false by default" do
      expect(Riffer::Agent::StructuredOutput.new(sentiment_params).prompted?).must_equal false
    end

    it "is true for the prompted strategy" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_params, strategy: :prompted)

      expect(so.prompted?).must_equal true
    end
  end

  describe "#prompt_instructions" do
    it "follows the schema with an example of its shape and a nudge to answer directly" do
      params = Riffer::Params.new
      params.required(:answer, :string, description: "The answer")
      params.required(:details, :object) do
        required :confidence, :string, enum: %w[low medium high]
        optional :follow_up, :string
      end
      params.required(:sources, :array) do
        required :id, :string
      end
      so = Riffer::Agent::StructuredOutput.new(params, strategy: :prompted)

      expect(so.prompt_instructions).must_equal <<~TEXT.chomp
        When you give your final answer, respond with only a JSON object that conforms to the following JSON Schema, with no other text before or after it:

        #{JSON.generate(so.json_schema)}

        Example of the shape (placeholder values):
        {"answer":"<string>","details":{"confidence":"low | medium | high","follow_up":"<string>"},"sources":[{"id":"<string>"}]}

        Only call tools when the request needs them. If you can answer directly, reply with the JSON object right away.
      TEXT
    end

    it "gives every schema type a placeholder in the example" do
      params = Riffer::Params.new
      params.required(:count, :integer)
      params.required(:score, :number)
      params.required(:active, :boolean)
      params.required(:level, :integer, enum: [1, 2, 3])
      params.required(:tags, :array, of: :string)
      params.required(:grid, :array, of: [:integer])
      params.required(:anything, :array)
      params.required(:metadata, :object)
      so = Riffer::Agent::StructuredOutput.new(params, strategy: :prompted)

      example = so.prompt_instructions[/^Example of the shape \(placeholder values\):\n(.+)$/, 1]

      expect(JSON.parse(example)).must_equal(
        {
          "count" => "<integer>",
          "score" => "<number>",
          "active" => "<boolean>",
          "level" => "1 | 2 | 3",
          "tags" => ["<string>"],
          "grid" => [["<integer>"]],
          "anything" => [],
          "metadata" => {},
        },
      )
    end

    it "shows the first variant of an AnyOf field in the example" do
      params = Riffer::Params.new
      params.required(:contact, :any_of) do
        variant { required :email, :string }
        variant { required :phone, :integer }
      end
      so = Riffer::Agent::StructuredOutput.new(params, strategy: :prompted)

      example = so.prompt_instructions[/^Example of the shape \(placeholder values\):\n(.+)$/, 1]

      expect(JSON.parse(example)).must_equal({ "contact" => { "email" => "<string>" } })
    end

    it "shows every primitive variant of an AnyOf field in the example" do
      params = Riffer::Params.new
      params.required(:quantity, :any_of) do
        variant :integer
        variant :string, enum: %w[some many]
      end
      so = Riffer::Agent::StructuredOutput.new(params, strategy: :prompted)

      example = so.prompt_instructions[/^Example of the shape \(placeholder values\):\n(.+)$/, 1]

      expect(JSON.parse(example)).must_equal({ "quantity" => "<integer> | some | many" })
    end

    it "shows the first variant of an array of AnyOf items in the example" do
      params = Riffer::Params.new
      params.required(:contacts, :array, of: :any_of) do
        variant { required :email, :string }
        variant { required :phone, :integer }
      end
      so = Riffer::Agent::StructuredOutput.new(params, strategy: :prompted)

      example = so.prompt_instructions[/^Example of the shape \(placeholder values\):\n(.+)$/, 1]

      expect(JSON.parse(example)).must_equal({ "contacts" => [{ "email" => "<string>" }] })
    end
  end

  describe "#initialize" do
    it "accepts a Params instance" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_params)

      expect(so.params).must_equal sentiment_params
    end

    it "generates json_schema from Params instance" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_params)

      expect(so.json_schema[:type]).must_equal "object"
      expect(so.json_schema[:properties].keys).must_equal ["sentiment"]
    end
  end

  describe "#parse_and_validate" do
    it "returns successful result for valid JSON" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_score_params)
      result = so.parse_and_validate('{"sentiment":"positive","score":0.9}')

      expect(result.success?).must_equal true
    end

    it "returns validated object with symbolized keys" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_score_params)
      result = so.parse_and_validate('{"sentiment":"positive","score":0.9}')

      expect(result.object).must_equal({ sentiment: "positive", score: 0.9 })
    end

    it "returns failure result for invalid JSON" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_params)
      result = so.parse_and_validate("not json")

      expect(result.failure?).must_equal true
    end

    it "includes JSON parse error message" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_params)
      result = so.parse_and_validate("not json")

      expect(result.error).must_match(/JSON parse error/)
    end

    it "returns failure result for validation errors" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_score_params)
      result = so.parse_and_validate('{"sentiment":"positive"}')

      expect(result.failure?).must_equal true
    end

    it "includes validation error message" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_score_params)
      result = so.parse_and_validate('{"sentiment":"positive"}')

      expect(result.error).must_match(/Validation error/)
    end

    it "returns failure result for wrong types" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_params)
      result = so.parse_and_validate('{"sentiment":123}')

      expect(result.failure?).must_equal true
    end

    it "returns successful result for JSON wrapped in a code fence" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_score_params)
      result = so.parse_and_validate("```json\n{\"sentiment\":\"positive\",\"score\":0.9}\n```")

      expect(result.object).must_equal({ sentiment: "positive", score: 0.9 })
    end

    it "returns the JSON text without a surrounding code fence" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_score_params)
      result = so.parse_and_validate("```json\n{\"sentiment\":\"positive\",\"score\":0.9}\n```")

      expect(result.json).must_equal '{"sentiment":"positive","score":0.9}'
    end

    it "returns no JSON text when validation fails" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_score_params)
      result = so.parse_and_validate('Here you go: {"sentiment":"positive"}')

      expect(result.json).must_be_nil
    end

    it "returns validation error for a recovered object that fails the schema" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_score_params)
      result = so.parse_and_validate('Here you go: {"sentiment":"positive"}')

      expect(result.error).must_match(/Validation error/)
    end

    it "returns JSON parse error for JSON that is not an object" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_params)
      result = so.parse_and_validate("[1, 2]")

      expect(result.error).must_match(/JSON parse error/)
    end

    it "returns JSON parse error for prose without an object" do
      so = Riffer::Agent::StructuredOutput.new(sentiment_params)
      result = so.parse_and_validate("The sentiment is positive.")

      expect(result.error).must_match(/JSON parse error/)
    end

    describe "with null optional fields" do
      let(:nested_params) do
        params = Riffer::Params.new
        params.required(:name, :string)
        params.required(:address, :object) do
          required :city, :string
          optional :zip, :string
        end
        params
      end

      let(:array_of_objects_params) do
        params = Riffer::Params.new
        params.required(:items, :array) do
          required :sku, :string
          optional :notes, :string
        end
        params
      end

      it "accepts null for a top-level optional field" do
        params = Riffer::Params.new
        params.required(:name, :string)
        params.optional(:age, :integer)
        so = Riffer::Agent::StructuredOutput.new(params)
        result = so.parse_and_validate('{"name":"John","age":null}')

        expect(result.success?).must_equal true
        expect(result.object[:name]).must_equal "John"
        expect(result.object[:age]).must_be_nil
      end

      it "accepts null for a nested optional field" do
        so = Riffer::Agent::StructuredOutput.new(nested_params)
        result = so.parse_and_validate('{"name":"John","address":{"city":"Toronto","zip":null}}')

        expect(result.success?).must_equal true
        expect(result.object[:address][:city]).must_equal "Toronto"
        expect(result.object[:address][:zip]).must_be_nil
      end

      it "accepts null for an optional field inside array of objects" do
        so = Riffer::Agent::StructuredOutput.new(array_of_objects_params)
        result = so.parse_and_validate('{"items":[{"sku":"ABC","notes":null}]}')

        expect(result.success?).must_equal true
        expect(result.object[:items].first[:sku]).must_equal "ABC"
        expect(result.object[:items].first[:notes]).must_be_nil
      end

      it "accepts absent optional fields the same as null" do
        params = Riffer::Params.new
        params.required(:name, :string)
        params.optional(:age, :integer)
        so = Riffer::Agent::StructuredOutput.new(params)
        result = so.parse_and_validate('{"name":"John"}')

        expect(result.success?).must_equal true
        expect(result.object[:age]).must_be_nil
      end

      it "still rejects null for required fields" do
        params = Riffer::Params.new
        params.required(:name, :string)
        params.optional(:age, :integer)
        so = Riffer::Agent::StructuredOutput.new(params)
        result = so.parse_and_validate('{"name":null,"age":25}')

        expect(result.failure?).must_equal true
        expect(result.error).must_match(/name is required/)
      end
    end
  end
end
