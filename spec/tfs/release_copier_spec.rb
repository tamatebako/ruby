# frozen_string_literal: true

require "digest"
require "fileutils"
require "tmpdir"

RSpec.describe Tfs::ReleaseCopier do
  let(:content) { "fake patched-source tarball bytes\0with binary" }
  let(:sha256) { Digest::SHA256.hexdigest(content) }
  let(:asset) { "tfs-ruby-3.3.7-src.tar.gz" }
  let(:base) { "https://example.test/dl/v0.2.13" }

  # A fetcher stub serving the given url => body map, 404ing anything else
  # like the real Tfs::HttpGet (NotFound is the legacy-fallback signal).
  def copier_serving(bodies)
    described_class.new("v0.2.13", base_url: "https://example.test/dl", fetcher: lambda { |url|
      bodies.fetch(url) { raise Tfs::HttpGet::NotFound, "HTTP 404 from #{url}" }
    })
  end

  # A sidecar-era release: the asset + its own write-once sidecar.
  def sidecar_mirror(line = "#{sha256}  #{asset}")
    { "#{base}/#{asset}.sha256" => "#{line}\n", "#{base}/#{asset}" => content }
  end

  # A pre-sidecar release: the legacy SHA256SUMS monolith only.
  def legacy_mirror(line = "#{sha256}  #{asset}")
    { "#{base}/SHA256SUMS" => "#{line}\n", "#{base}/#{asset}" => content }
  end

  it "copies the asset byte-identical and restages the sha256 sidecar" do
    Dir.mktmpdir do |dir|
      verified = copier_serving(sidecar_mirror).copy(asset, dir)
      expect(verified).to eq(sha256)
      expect(File.binread(File.join(dir, asset))).to eq(content)
      expect(File.read(File.join(dir, "#{asset}.sha256"))).to eq("#{sha256}  #{asset}\n")
    end
  end

  it "accepts the sha256sum binary-mode marker and an uppercase sum in the sidecar" do
    Dir.mktmpdir do |dir|
      verified = copier_serving(sidecar_mirror("#{sha256.upcase} *#{asset}")).copy(asset, dir)
      expect(verified).to eq(sha256)
    end
  end

  it "prefers the asset's own sidecar over a legacy SHA256SUMS when both are present" do
    Dir.mktmpdir do |dir|
      bodies = sidecar_mirror.merge("#{base}/SHA256SUMS" => "#{"0" * 64}  #{asset}\n")
      verified = copier_serving(bodies).copy(asset, dir)
      expect(verified).to eq(sha256)
    end
  end

  it "falls back to the legacy SHA256SUMS when the sidecar is absent (pre-sidecar release)" do
    Dir.mktmpdir do |dir|
      verified = copier_serving(legacy_mirror).copy(asset, dir)
      expect(verified).to eq(sha256)
      expect(File.read(File.join(dir, "#{asset}.sha256"))).to eq("#{sha256}  #{asset}\n")
    end
  end

  it "refuses a corrupted download, naming the asset, and deletes it" do
    Dir.mktmpdir do |dir|
      expect { copier_serving(sidecar_mirror("#{"0" * 64}  #{asset}")).copy(asset, dir) }
        .to raise_error(Tfs::ReleaseCopier::Error, /#{Regexp.escape(asset)}: sha256 mismatch.*copy refused/)
      expect(File.exist?(File.join(dir, asset))).to be(false)
      expect(File.exist?(File.join(dir, "#{asset}.sha256"))).to be(false)
    end
  end

  it "refuses a malformed sidecar, naming the asset and release" do
    Dir.mktmpdir do |dir|
      expect { copier_serving(sidecar_mirror("#{sha256}  tfs-ruby-3.4.1-src.tar.gz")).copy(asset, dir) }
        .to raise_error(Tfs::ReleaseCopier::Error,
                        /#{Regexp.escape(asset)}: malformed #{Regexp.escape(asset)}\.sha256 sidecar.*v0\.2\.13/)
    end
  end

  it "fails loudly, naming the asset, when the sidecar is absent and the legacy SHA256SUMS lacks it" do
    Dir.mktmpdir do |dir|
      expect { copier_serving(legacy_mirror("#{sha256}  tfs-ruby-3.4.1-src.tar.gz")).copy(asset, dir) }
        .to raise_error(Tfs::ReleaseCopier::Error, /#{Regexp.escape(asset)} not found in the SHA256SUMS.*v0\.2\.13/)
    end
  end

  it "wraps a fetch failure naming the asset and the release" do
    Dir.mktmpdir do |dir|
      expect { copier_serving({}).copy(asset, dir) }
        .to raise_error(Tfs::ReleaseCopier::Error, /#{Regexp.escape(asset)}: cannot copy from release v0\.2\.13: HTTP 404/)
    end
  end
end
