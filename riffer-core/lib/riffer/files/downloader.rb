# frozen_string_literal: true
# rbs_inline: enabled

require "faraday"
require "uri"

class Riffer::Files::Downloader
  MAX_REDIRECTS = 3 #: Integer

  # Faraday rebuilds every query string from a params hash, which reorders and
  # re-escapes it. This encoder passes the query through untouched, so each
  # request goes to exactly the URL it was given.
  module RawQuery
    #--
    # @rbs query: String?
    # @rbs return: Hash[String, nil]
    def self.decode(query)
      query.to_s.empty? ? {} : { query.to_s => nil }
    end

    #--
    # @rbs params: Hash[String, untyped]
    # @rbs return: String
    def self.encode(params)
      params.keys.join("&")
    end
  end
  private_constant :RawQuery

  #--
  # @rbs files: Array[Riffer::Messages::User::FilePart]
  # @rbs return: Array[String]
  def call(files)
    files.map do |file|
      url = file.url
      unless url
        raise Riffer::FileDataMissingError,
              "#{file.filename || file.media_type} has no URL to download; a file loaded without its content " \
              "needs a config.files.downloader that supplies its bytes"
      end

      download(url)
    end
  end

  private

  #--
  # @rbs url: String
  # @rbs return: String
  def download(url)
    redirects = 0
    loop do
      response = get(url)
      return response.body.to_s if response.success?

      location = response.headers["location"]
      unless location && response.status.between?(300, 399)
        raise Riffer::FileDownloadError, "File download failed, status: #{response.status}"
      end
      raise Riffer::FileDownloadError, "Too many redirects" if redirects == MAX_REDIRECTS

      redirects += 1
      url = URI.join(url, location).to_s
    end
  rescue Faraday::Error, URI::Error => e
    raise Riffer::FileDownloadError, "Error downloading file: #{e.message}"
  end

  #--
  # @rbs url: String
  # @rbs return: Faraday::Response
  def get(url)
    uri = URI.parse(url)
    raise Riffer::FileDownloadError, "Unsupported URL scheme: #{uri.scheme}" unless uri.is_a?(URI::HTTP)
    # Net::HTTP connects to localhost when the host is empty.
    raise Riffer::FileDownloadError, "Invalid file URL: missing host" if uri.host.to_s.empty?

    Faraday.new(request: { params_encoder: RawQuery }).get(uri)
  end
end
