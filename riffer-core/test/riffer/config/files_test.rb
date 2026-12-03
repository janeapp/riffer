# frozen_string_literal: true

require "test_helper"

describe Riffer::Config::Files do
  describe "#allow_downloads" do
    it "initializes allow_downloads to false" do
      files = Riffer::Config::Files.new

      expect(files.allow_downloads).must_equal false
    end

    it "coerces a 'true' string for allow_downloads" do
      files = Riffer::Config::Files.new
      files.allow_downloads = "true"

      expect(files.allow_downloads).must_equal true
    end

    it "coerces a 'false' string for allow_downloads" do
      files = Riffer::Config::Files.new
      files.allow_downloads = "false"

      expect(files.allow_downloads).must_equal false
    end

    it "raises for an unrecognized allow_downloads value" do
      files = Riffer::Config::Files.new

      expect { files.allow_downloads = "yes" }.must_raise Riffer::ArgumentError
    end
  end

  describe "#downloader" do
    it "initializes downloader to a Downloader instance" do
      files = Riffer::Config::Files.new

      expect(files.downloader).must_be_instance_of Riffer::Files::Downloader
    end

    it "allows setting downloader to any object responding to #call" do
      files = Riffer::Config::Files.new
      downloader = ->(files) { files.map { "" } }
      files.downloader = downloader

      expect(files.downloader).must_be_same_as downloader
    end

    it "raises for a downloader that doesn't respond to #call" do
      files = Riffer::Config::Files.new

      expect { files.downloader = Object.new }.must_raise Riffer::ArgumentError
    end
  end
end
