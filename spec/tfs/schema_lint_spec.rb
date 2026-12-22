# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Tfs::SchemaLint do
  it "validates the repository's versions.yml and every patch manifest" do
    expect(described_class.new.errors).to eq([])
  end

  it "accepts a prerelease version row with its official tarball URL" do
    Dir.mktmpdir do |dir|
      manifest = File.join(dir, "versions.yml")
      File.write(manifest, <<~YAML)
        versions:
          4.1.0-preview2:
            url: https://cache.ruby-lang.org/pub/ruby/4.1/ruby-4.1.0-preview2.tar.gz
            sha256: #{'a' * 64}
            line: "4.1"
            scenarios: [linux-gnu]
      YAML
      lint = described_class.new(targets: { File.join(Tfs::SchemaLint::SCHEMA_ROOT, "versions.schema.yml") => [manifest] })
      expect(lint.errors).to eq([])
    end
  end

  it "rejects a prerelease URL that does not follow the official tarball pattern" do
    Dir.mktmpdir do |dir|
      manifest = File.join(dir, "versions.yml")
      File.write(manifest, <<~YAML)
        versions:
          4.1.0-preview2:
            url: https://example.com/ruby-4.1.0-preview2.tar.gz
            sha256: #{'a' * 64}
            line: "4.1"
      YAML
      lint = described_class.new(targets: { File.join(Tfs::SchemaLint::SCHEMA_ROOT, "versions.schema.yml") => [manifest] })
      expect(lint).not_to be_valid
    end
  end

  it "names the offending manifest and rule on violations" do
    Dir.mktmpdir do |dir|
      bad = File.join(dir, "patch-1.1.yaml")
      File.write(bad, <<~YAML)
        version: "1.1"
        patches:
          - feature: ok_feature
            file: ok_feature.patch
          - file: missing-feature-name.patch
      YAML
      lint = described_class.new(targets: { File.join(Tfs::SchemaLint::SCHEMA_ROOT, "patches.schema.yml") => [bad] })
      expect(lint).not_to be_valid
      expect(lint.errors.first).to include(bad)
    end
  end
end
