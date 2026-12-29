# frozen_string_literal: true

require "net/http"
require "uri"

module Tfs
  # Minimal plain-text GET with redirect following (official listings).
  class HttpGet
    # Raised when the URL cannot be fetched.
    class Error < StandardError; end

    # Raised when the URL answers HTTP 404: the asset is absent. The
    # sidecar readers treat this as the legacy-fallback signal (a release
    # predating the per-asset sidecars, invariant 7), never as a transient
    # failure to retry.
    class NotFound < Error; end

    MAX_REDIRECTS = 5

    def self.body(url, headers: {})
      uri = URI.parse(url)
      MAX_REDIRECTS.times do
        Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https") do |http|
          request = Net::HTTP::Get.new(uri)
          headers.each { |name, value| request[name] = value }
          response = http.request(request)
          case response
          when Net::HTTPSuccess
            return response.body
          when Net::HTTPRedirection
            uri = URI.parse(response.fetch("location"))
          when Net::HTTPNotFound
            raise NotFound, "HTTP 404 from #{uri}"
          else
            raise Error, "HTTP #{response.code} from #{uri}"
          end
        end
      end
      raise Error, "too many redirects from #{url}"
    rescue SystemCallError, SocketError, Timeout::Error => e
      raise Error, "cannot fetch #{url}: #{e.message}"
    end
  end
end
