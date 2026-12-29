# frozen_string_literal: true

require "digest"
require "fileutils"
require "stringio"
require "tmpdir"

RSpec.describe Tfs::PreviewRehearsal do
  def build_repo(dir)
    repo = File.join(dir, "repo")
    FileUtils.mkdir_p(File.join(repo, "patches"))
    FileUtils.cp_r(File.join(SPEC_FIXTURES, "patches", "9.9"), File.join(repo, "patches", "9.9"))
    File.write(File.join(repo, "versions.yml"), "versions: {}\n")
    repo
  end

  def build_tarball(dir, version)
    tree = File.join(dir, "ruby-#{version}")
    FileUtils.mkdir_p(File.join(tree, "sub"))
    File.write(File.join(tree, "hello.txt"), "line one\nline two\nline three\n")
    File.write(File.join(tree, "sub", "inner.txt"), "inner file, untouched\n")
    tarball = File.join(dir, "ruby-#{version}.tar.gz")
    raise "tar failed" unless system("tar", "-czf", tarball, "-C", dir, "ruby-#{version}")

    tarball
  end

  def sha256(path)
    Digest::SHA256.file(path).hexdigest
  end

  it "stages, lints and emits a release-shaped tarball plus its .sha256 sidecar without touching versions.yml" do
    Dir.mktmpdir do |dir|
      repo = build_repo(dir)
      tarball = build_tarball(dir, "9.9.9-preview1")
      versions_before = File.read(File.join(repo, "versions.yml"))
      out = File.join(dir, "mirror")
      out_io = StringIO.new
      result = described_class.new(repo_root: repo, stdout: out_io).rehearse(
        version: "9.9.9-preview1", tarball: tarball, sha256: sha256(tarball), output_dir: out
      )

      expect(out_io.string).to include("OK 9.9.9-preview1 (1 patches apply cleanly)")
      expect(result.patches).to eq(["tiny.patch"])
      asset = result.assets.first
      expect(File.basename(asset.path)).to eq("tfs-ruby-9.9.9-preview1-src.tar.gz")
      expect(asset.sha256).to eq(sha256(asset.path))
      sidecar = File.join(out, "tfs-ruby-9.9.9-preview1-src.tar.gz.sha256")
      expect(result.sidecars).to eq([sidecar])
      expect(File.read(sidecar)).to eq("#{asset.sha256}  tfs-ruby-9.9.9-preview1-src.tar.gz\n")
      expect(Dir.glob(File.join(out, "SHA256SUMS"))).to be_empty
      expect(File.read(File.join(repo, "versions.yml"))).to eq(versions_before)

      extract = File.join(dir, "extract")
      FileUtils.mkdir_p(extract)
      raise "extract failed" unless system("tar", "-xzf", asset.path, "-C", extract)

      tree = File.join(extract, "tfs-ruby-9.9.9-preview1-src")
      expect(File.read(File.join(tree, "hello.txt"))).to eq("line one\nline two (tebako patched)\nline three\n")
      expect(File.read(File.join(tree, "sub", "inner.txt"))).to eq("inner file, untouched\n")
    end
  end

  it "packs deterministically (identical tree => identical bytes)" do
    Dir.mktmpdir do |dir|
      repo = build_repo(dir)
      tarball = build_tarball(dir, "9.9.9-preview1")
      first = described_class.new(repo_root: repo, stdout: StringIO.new).rehearse(
        version: "9.9.9-preview1", tarball: tarball, sha256: sha256(tarball), output_dir: File.join(dir, "out1")
      )
      second = described_class.new(repo_root: repo, stdout: StringIO.new).rehearse(
        version: "9.9.9-preview1", tarball: tarball, sha256: sha256(tarball), output_dir: File.join(dir, "out2")
      )

      expect(first.assets.first.sha256).to eq(second.assets.first.sha256)
    end
  end

  it "fails named on a sha256 mismatch without emitting anything" do
    Dir.mktmpdir do |dir|
      repo = build_repo(dir)
      tarball = build_tarball(dir, "9.9.9-preview1")
      out = File.join(dir, "mirror")
      expect do
        described_class.new(repo_root: repo, stdout: StringIO.new).rehearse(
          version: "9.9.9-preview1", tarball: tarball, sha256: "0" * 64, output_dir: out
        )
      end.to raise_error(Tfs::PreviewRehearsal::Error, /sha256 mismatch/)
      expect(Dir.glob(File.join(out, "*"))).to be_empty
    end
  end

  it "fails the apply-clean lint for a patch that does not apply" do
    Dir.mktmpdir do |dir|
      repo = build_repo(dir)
      line_dir = File.join(repo, "patches", "9.9")
      File.write(File.join(line_dir, "bogus.patch"), <<~PATCH)
        diff --git a/hello.txt b/hello.txt
        --- a/hello.txt
        +++ b/hello.txt
        @@ -1,3 +1,3 @@
        -this context does not exist
        +patched
      PATCH
      File.write(File.join(line_dir, "patch-9.9.yaml"), <<~YAML)
        version: "9.9"
        patches:
          - feature: tiny
            file: tiny.patch
          - feature: bogus
            file: bogus.patch
      YAML
      tarball = build_tarball(dir, "9.9.9-preview1")
      out = File.join(dir, "mirror")
      expect do
        described_class.new(repo_root: repo, stdout: StringIO.new).rehearse(
          version: "9.9.9-preview1", tarball: tarball, sha256: sha256(tarball), output_dir: out
        )
      end.to raise_error(Tfs::SourcePrep::ApplyError, /FAIL 9\.9\.9-preview1 bogus\.patch/)
      expect(Dir.glob(File.join(out, "*"))).to be_empty
    end
  end
end
