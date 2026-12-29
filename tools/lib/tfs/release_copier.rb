# frozen_string_literal: true

require "digest"
require "fileutils"

module Tfs
  # Verified carry-forward of a release asset: download one tarball from a
  # PREVIOUS tamatebako/ruby release together with that asset's published
  # `<asset>.sha256` sidecar (the write-once trust anchor; a pre-sidecar
  # release's legacy SHA256SUMS is the fallback, invariant 7), re-verify
  # the bytes against the published sum, and restage tarball + sidecar for
  # the new release. The copied bytes stay byte-identical with what the
  # previous release published — never re-packed, never mutated — and a
  # mismatch is a named failure (the download is deleted), never a silently
  # stale or corrupted copy.
  class ReleaseCopier
    # Raised on any copy failure, naming the asset.
    class Error < StandardError; end

    REPO = "tamatebako/ruby"
    RELEASE_URL = "https://github.com/#{REPO}/releases/download"

    # tag:     the previous release tag to copy from.
    # fetcher: #call(url) -> String body (Tfs::HttpGet.method(:body) in
    #          production; a stub in specs).
    def initialize(tag, fetcher: HttpGet.method(:body), base_url: RELEASE_URL)
      @tag = tag
      @fetcher = fetcher
      @base_url = "#{base_url}/#{tag}"
    end

    # Copies <asset> (e.g. tfs-ruby-3.3.7-src.tar.gz) into <dest_dir> and
    # writes its write-once <asset>.sha256 sidecar next to it — the
    # release-asset shape release-src publishes. Returns the verified
    # sha256.
    def copy(asset, dest_dir)
      expected = expected_sha256(asset)
      FileUtils.mkdir_p(dest_dir)
      tarball = File.join(dest_dir, asset)
      File.binwrite(tarball, @fetcher.call("#{@base_url}/#{asset}"))
      actual = Digest::SHA256.file(tarball).hexdigest
      unless actual == expected
        FileUtils.rm_f(tarball)
        raise Error, "#{asset}: sha256 mismatch against release #{@tag}'s published checksum " \
                     "(expected #{expected}, got #{actual}); copy refused, download deleted"
      end

      File.write("#{tarball}.sha256", "#{expected}  #{asset}\n")
      expected
    rescue HttpGet::Error => e
      raise Error, "#{asset}: cannot copy from release #{@tag}: #{e.message}"
    end

    private

    # The asset's published sha256: its own write-once `<asset>.sha256`
    # sidecar first; a pre-sidecar release (the sidecar 404s) falls back to
    # the legacy SHA256SUMS monolith.
    def expected_sha256(asset)
      sidecar_sha256(asset) || legacy_sha256(asset)
    end

    # The sidecar body's declared sha256 — strictly the trust-anchor
    # grammar (`<64 hex>  <asset>`, the asset naming itself); anything else
    # is a named error, never silently skipped.
    def sidecar_sha256(asset)
      name = "#{asset}.sha256"
      body = @fetcher.call("#{@base_url}/#{name}")
      sha256, file = body.strip.split(/\s+/, 2)
      unless sha256&.match?(/\A[0-9a-f]{64}\z/i) && file&.sub(/\A\*/, "") == asset
        raise Error, "#{asset}: malformed #{name} sidecar in release #{@tag} " \
                     "(want \"<sha256>  #{asset}\", got #{body.inspect})"
      end

      sha256.downcase
    rescue HttpGet::NotFound
      nil
    end

    # The legacy index fallback: a pre-sidecar release's SHA256SUMS.
    def legacy_sha256(asset)
      @fetcher.call("#{@base_url}/SHA256SUMS").each_line do |line|
        sha256, file = line.strip.split(/\s+/, 2)
        return sha256.downcase if file&.sub(/\A\*/, "") == asset && sha256.match?(/\A[0-9a-f]{64}\z/i)
      end
      raise Error, "#{asset} not found in the SHA256SUMS of #{REPO} release #{@tag}"
    end
  end
end
