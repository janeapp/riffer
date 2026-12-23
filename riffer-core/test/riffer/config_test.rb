# frozen_string_literal: true

require "test_helper"
require "tmpdir"

describe Riffer::Config do
  describe "#initialize" do
    it "initializes every section" do
      config = Riffer::Config.new
      sections = %i[
        amazon_bedrock anthropic azure gemini google_cloud openai openrouter skills tracing files
        future
      ]

      classes = sections.map { |section| config.public_send(section).class }

      expect(classes).must_equal [
        Riffer::Config::AmazonBedrock,
        Riffer::Config::Anthropic,
        Riffer::Config::Azure,
        Riffer::Config::Gemini,
        Riffer::Config::GoogleCloud,
        Riffer::Config::OpenAI,
        Riffer::Config::OpenRouter,
        Riffer::Config::Skills,
        Riffer::Config::Tracing,
        Riffer::Config::Files,
        Riffer::Config::Future,
      ]
    end
  end

  describe "stream_request_bodies" do
    it "defaults to false" do
      expect(Riffer::Config.new.stream_request_bodies).must_equal false
    end

    it "coerces boolean spellings" do
      config = Riffer::Config.new
      values = ["true", "1", 1, true, "false", "0", 0, nil].map do |value|
        config.stream_request_bodies = value
        config.stream_request_bodies
      end

      expect(values).must_equal [true, true, true, true, false, false, false, false]
    end

    it "raises for an unrecognized value" do
      error = expect { Riffer::Config.new.stream_request_bodies = "yes" }.must_raise Riffer::ArgumentError

      expect(error.message).must_match(/\Astream_request_bodies must be a boolean/)
    end
  end

  describe "#azure_openai" do
    it "reports a deprecation" do
      error = expect { Riffer::Config.new.azure_openai }.must_raise Riffer::DeprecationError

      expect(error.message).must_include "[azure_openai_config] config.azure_openai is deprecated"
    end

    it "returns the azure section" do
      config = Riffer::Config.new

      expect(allow_deprecations { config.azure_openai }).must_be_same_as config.azure
    end
  end

  describe "tool_runtime" do
    it "defaults to Inline instance" do
      config = Riffer::Config.new

      expect(config.tool_runtime).must_be_instance_of Riffer::Tools::Runtime::Inline
    end

    it "allows setting tool_runtime" do
      config = Riffer::Config.new
      config.tool_runtime = Riffer::Tools::Runtime::Threaded

      expect(config.tool_runtime).must_equal Riffer::Tools::Runtime::Threaded
    end

    it "raises for invalid tool_runtime" do
      config = Riffer::Config.new

      expect { config.tool_runtime = nil }.must_raise Riffer::ArgumentError
    end

    it "raises for string tool_runtime" do
      config = Riffer::Config.new

      expect { config.tool_runtime = "invalid" }.must_raise Riffer::ArgumentError
    end
  end

  describe "message_id_strategy" do
    it "defaults to :none" do
      config = Riffer::Config.new

      expect(config.message_id_strategy).must_equal :none
    end

    it "accepts :none" do
      config = Riffer::Config.new
      config.message_id_strategy = :none

      expect(config.message_id_strategy).must_equal :none
    end

    it "accepts :uuid" do
      config = Riffer::Config.new
      config.message_id_strategy = :uuid

      expect(config.message_id_strategy).must_equal :uuid
    end

    it "accepts :uuidv7" do
      config = Riffer::Config.new
      config.message_id_strategy = :uuidv7

      expect(config.message_id_strategy).must_equal :uuidv7
    end

    it "raises for unknown symbols" do
      config = Riffer::Config.new

      expect { config.message_id_strategy = :ulid }.must_raise Riffer::ArgumentError
    end

    it "raises for string values" do
      config = Riffer::Config.new

      expect { config.message_id_strategy = "uuid" }.must_raise Riffer::ArgumentError
    end

    it "raises for nil" do
      config = Riffer::Config.new

      expect { config.message_id_strategy = nil }.must_raise Riffer::ArgumentError
    end
  end

  describe "deprecations" do
    it "defaults to :warn" do
      expect(Riffer::Config.new.deprecations).must_equal :warn
    end

    it "accepts each mode" do
      config = Riffer::Config.new

      Riffer::Deprecation::MODES.each do |mode|
        config.deprecations = mode

        expect(config.deprecations).must_equal mode
      end
    end

    it "accepts a callable" do
      config = Riffer::Config.new
      handler = ->(_event) {}
      config.deprecations = handler

      expect(config.deprecations).must_equal handler
    end

    it "raises on an unknown mode" do
      expect { Riffer::Config.new.deprecations = :log }.must_raise Riffer::ArgumentError
      expect { Riffer::Config.new.deprecations = "warn" }.must_raise Riffer::ArgumentError
    end
  end

  describe "silenced_deprecations" do
    it "defaults to an empty list" do
      expect(Riffer::Config.new.silenced_deprecations).must_equal []
    end

    it "stores a frozen copy of the ids" do
      config = Riffer::Config.new
      ids = [:azure_openai_config]
      config.silenced_deprecations = ids
      ids << :azure_openai_class

      expect(config.silenced_deprecations).must_equal [:azure_openai_config]
      expect(config.silenced_deprecations).must_be :frozen?
    end

    it "raises for anything but an Array of Symbols" do
      config = Riffer::Config.new

      error = expect { config.silenced_deprecations = :azure_openai_config }.must_raise Riffer::ArgumentError
      expect(error.message).must_include "silenced_deprecations must be an Array of Symbols"
      expect { config.silenced_deprecations = [:azure_openai_config, "azure_openai_class"] }.must_raise Riffer::ArgumentError
      expect { config.silenced_deprecations = nil }.must_raise Riffer::ArgumentError
    end
  end

  describe "catalog_files" do
    it "defaults to an empty list and an empty catalog" do
      config = Riffer::Config.new

      expect(config.catalog_files).must_equal []
      expect(config.catalog.empty?).must_equal true
    end

    it "stores Pathnames as Strings" do
      config = Riffer::Config.new
      config.catalog_files = [Pathname.new("config/riffer/models.json")]

      expect(config.catalog_files).must_equal ["config/riffer/models.json"]
    end

    it "raises when not an Array of paths" do
      config = Riffer::Config.new

      expect { config.catalog_files = "config/riffer/models.json" }.must_raise Riffer::ArgumentError
      expect { config.catalog_files = [1] }.must_raise Riffer::ArgumentError
    end

    it "drops the built catalog when the files change" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "models.json")
        models = { "openai/gpt-5.1" => { pricing: { input: 1, output: 2 } } }
        File.write(path, JSON.generate({ version: 1, models: models }))
        config = Riffer::Config.new
        config.catalog
        config.catalog_files = [path]

        expect(config.catalog.rates_for("openai/gpt-5.1")).wont_be_nil
      end
    end
  end
end
