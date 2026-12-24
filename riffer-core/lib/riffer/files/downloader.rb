# frozen_string_literal: true
# rbs_inline: enabled

require "faraday"
require "ipaddr"
require "socket"
require "uri"

class Riffer::Files::Downloader
  MAX_REDIRECTS = 3 #: Integer

  # The internal ranges that IPAddr's own predicates don't cover.
  OTHER_INTERNAL_RANGES = ["0.0.0.0/8", "100.64.0.0/10", "::/128"].map { |range| IPAddr.new(range) } #: Array[IPAddr]
  private_constant :OTHER_INTERNAL_RANGES

  # Faraday rebuilds every query string from a params hash, which reorders and
  # re-escapes it. This encoder passes the query through untouched, so each
  # request goes to exactly the URL it was given.
  module RawQuery
    # @rbs query: String?
    # @rbs return: Hash[String, nil]
    def self.decode(query)
      query.to_s.empty? ? {} : { query.to_s => nil }
    end

    # @rbs params: Hash[String, untyped]
    # @rbs return: String
    def self.encode(params)
      params.keys.join("&")
    end
  end
  private_constant :RawQuery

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

  # @rbs url: String
  # @rbs return: String
  def download(url)
    redirects = 0
    loop do
      response = get(url)
      return response.body.to_s if response.success?

      location = response.headers["location"]
      status = response.status #: Integer
      unless location && status.between?(300, 399)
        raise Riffer::FileDownloadError, "File download failed, status: #{status}"
      end
      raise Riffer::FileDownloadError, "Too many redirects" if redirects == MAX_REDIRECTS

      redirects += 1
      url = URI.join(url, location).to_s
    end
  rescue Faraday::Error, URI::Error, SocketError => e
    raise Riffer::FileDownloadError, "Error downloading file: #{e.message}"
  end

  # @rbs url: String
  # @rbs return: Faraday::Response
  def get(url)
    uri = URI.parse(url)
    raise Riffer::FileDownloadError, "Unsupported URL scheme: #{uri.scheme}" unless uri.is_a?(URI::HTTP)
    # Net::HTTP connects to localhost when the host is empty.
    raise Riffer::FileDownloadError, "Invalid file URL: missing host" if uri.host.to_s.empty?
    raise Riffer::FileDownloadError, "File URL not allowed: #{uri.scheme}://#{uri.host}" unless allowed?(uri)

    Faraday.new(request: { params_encoder: RawQuery }).get(uri)
  end

  # @rbs uri: URI::HTTP
  # @rbs return: boolish
  def allowed?(uri)
    uri.is_a?(URI::HTTPS) && public_host?(uri.hostname.to_s)
  end

  # The request looks the host up again, so a DNS server that changes its
  # answer in between gets past this check.
  #
  # @rbs host: String
  # @rbs return: bool
  def public_host?(host)
    resolve(host).none? { |address| internal?(IPAddr.new(address).native) }
  end

  # @rbs host: String
  # @rbs return: Array[String]
  def resolve(host)
    Addrinfo.getaddrinfo(host, nil, nil, :STREAM).map(&:ip_address)
  end

  # @rbs address: IPAddr
  # @rbs return: bool
  def internal?(address)
    address.private? || address.loopback? || address.link_local? ||
      OTHER_INTERNAL_RANGES.any? { |range| range.include?(address) }
  end
end
