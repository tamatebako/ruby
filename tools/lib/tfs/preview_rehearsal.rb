# frozen_string_literal: true

require "digest"
require "fileutils"
require "rubygems/package"
require "tmpdir"
require "yaml"
require "zlib"

module Tfs
  # Pre-release rehearsal: pins one prerelease (or any manifest-accepted)
  # ruby version into a TEMPORARY versions manifest, stages the patched
  # source tree for the requested scenarios, runs the apply-clean lint,
  # and emits release-shaped source tarballs plus each tarball's write-once
  # `<asset>.sha256` sidecar into an output directory suitable for
  # SourceFetcher's `--src-mirror file://...`. The repository's versions.yml
  # is never touched.
  class PreviewRehearsal
    DEFAULT_REPO_ROOT = File.expand_path("../../..", __dir__).freeze
    DEFAULT_SCENARIOS = %w[linux-gnu].freeze

    # Deterministic roll constants (README § "Reproducible tarballs"):
    # sorted members, epoch mtime, numeric root ownership.
    TAR_MTIME = 0
    TAR_UID = 0
    TAR_GID = 0

    # Raised on invalid rehearsal input.
    class Error < ArgumentError; end

    # One emitted release-shaped asset: tarball path and sha256.
    Asset = Struct.new(:path, :sha256, keyword_init: true)

    # The rehearsal outcome: the version, the linted patch names, the
    # emitted assets and the mirror's write-once sidecar paths.
    Result = Struct.new(:version, :patches, :assets, :sidecars, keyword_init: true)

    # One tar member collected from the staged tree.
    Entry = Struct.new(:name, :path, :mode, :type, :size, :linkname, keyword_init: true)

    def initialize(repo_root: DEFAULT_REPO_ROOT, stdout: $stdout)
      @repo_root = repo_root
      @patches_root = File.join(repo_root, "patches")
      @stdout = stdout
    end

    # Rehearse +version+. +tarball+ is a local path or an http(s) URL,
    # +sha256+ its expected digest, +output_dir+ the mirror directory, and
    # +scenarios+ the platform scenarios to stage (Tfs::Versions::SCENARIOS).
    def rehearse(version:, tarball:, sha256:, output_dir:, scenarios: DEFAULT_SCENARIOS)
      validate_input!(version, tarball, sha256, scenarios)
      FileUtils.mkdir_p(output_dir)
      Dir.mktmpdir("tfs-preview-") do |workdir|
        manifest = write_versions_manifest(workdir, version, tarball, sha256, scenarios)
        versions = Tfs::Versions.new(manifest)
        cache_dir = File.join(workdir, "cache")
        seed_cache!(cache_dir, version, tarball, sha256)
        prep = Tfs::SourcePrep.new(versions: versions,
                                   selection: Tfs::PatchSelection.new(@patches_root),
                                   cache_dir: cache_dir)
        patches = lint!(prep, version, workdir)
        assets = scenarios.flat_map { |scenario| stage_and_pack!(prep, version, scenario, workdir, output_dir) }
        Result.new(version: version, patches: patches, assets: assets,
                   sidecars: write_sidecars(output_dir))
      end
    end

    private

    def validate_input!(version, tarball, sha256, scenarios)
      unless version.is_a?(String) && Tfs::Versions::NAME_FORMAT.match?(version)
        raise Error, "invalid version #{version.inspect} (expected e.g. 4.1.0-preview2)"
      end
      unless sha256.is_a?(String) && Tfs::Versions::SHA256_FORMAT.match?(sha256)
        raise Error, "sha256 must be 64 lowercase hex chars, got #{sha256.inspect}"
      end
      unless scenarios.is_a?(Array) && !scenarios.empty? && scenarios.uniq.length == scenarios.length
        raise Error, "scenarios must be a non-empty list without repeats"
      end
      unknown = scenarios - Tfs::Versions::SCENARIOS
      raise Error, "unknown scenarios #{unknown.inspect} (known: #{Tfs::Versions::SCENARIOS.join(", ")})" if unknown.any?
      return if url?(tarball)

      unless tarball.is_a?(String) && File.file?(tarball)
        raise Error, "tarball #{tarball.inspect} is neither an http(s) URL nor a readable file"
      end
    end

    def url?(tarball)
      tarball.is_a?(String) && tarball.match?(%r{\Ahttps?://})
    end

    # The rehearsal's temporary versions manifest (the repo's versions.yml
    # is never read or written).
    def write_versions_manifest(workdir, version, tarball, sha256, scenarios)
      line, = Tfs::Versions.split_name(version)
      url = url?(tarball) ? tarball : "file://#{File.expand_path(tarball)}"
      path = File.join(workdir, "versions.yml")
      File.write(path, YAML.dump(
                          "versions" => {
                            version => {
                              "url" => url,
                              "sha256" => sha256,
                              "line" => line,
                              # Versions requires linux-gnu in every manifest
                              # entry; the staging list stays the caller's.
                              "scenarios" => (scenarios + ["linux-gnu"]).uniq
                            }
                          }
                        ))
      path
    end

    # A local tarball is verified and seeded into the scratch cache so
    # SourcePrep never touches the network; a URL is downloaded and
    # sha256-verified by SourcePrep itself.
    def seed_cache!(cache_dir, version, tarball, sha256)
      return if url?(tarball)

      actual = Digest::SHA256.file(tarball).hexdigest
      raise Error, "#{tarball}: sha256 mismatch (expected #{sha256}, got #{actual})" unless actual == sha256

      FileUtils.mkdir_p(cache_dir)
      FileUtils.cp(tarball, File.join(cache_dir, "ruby-#{version}.tar.gz"))
    end

    # Apply-clean lint of the full selected patch set against the pristine
    # tree (the same behavior as tools/lint).
    def lint!(prep, version, workdir)
      lint_dir = File.join(workdir, "lint")
      FileUtils.mkdir_p(lint_dir)
      checked = prep.check(version, lint_dir)
      @stdout.puts "OK #{version} (#{checked.size} patches apply cleanly)"
      checked
    end

    def stage_and_pack!(prep, version, scenario, workdir, output_dir)
      Tfs::Versions::SCENARIO_BUILDS.fetch(scenario).map do |build|
        stage_root = File.join(workdir, "stage", scenario, "pass#{build[:pass]}")
        tree = prep.prepare(version, stage_root, platform: build[:platform], pass: build[:pass])
        asset = "tfs-ruby-#{version}-src#{build[:suffix]}.tar.gz"
        dest = File.join(output_dir, asset)
        pack_tree(File.dirname(tree), File.basename(tree), dest)
        Asset.new(path: dest, sha256: Digest::SHA256.file(dest).hexdigest)
      end
    end

    # The mirror's per-asset checksum sidecars: every release-shaped
    # tarball this output directory holds gets its own write-once
    # `<asset>.sha256` in the `sha256  asset` format the SourceFetcher
    # contract reads — the release-asset shape, with no SHA256SUMS
    # monolith. Returns the sidecar paths, sorted by asset name.
    def write_sidecars(output_dir)
      Dir.glob(File.join(output_dir, "tfs-ruby-*-src*.tar.gz")).sort.map do |asset|
        sidecar = "#{asset}.sha256"
        File.write(sidecar, "#{Digest::SHA256.file(asset).hexdigest}  #{File.basename(asset)}\n")
        sidecar
      end
    end

    # Deterministic tar.gz pack (README § "Reproducible tarballs"): member
    # order sorted, mtime 0, numeric uid/gid 0, empty uname/gname, gzip
    # mtime 0. Pure Ruby, so macOS (bsdtar has no clamp flags) and GNU
    # hosts produce the same bytes for the same tree.
    def pack_tree(stage_dir, root_name, dest)
      root = File.join(stage_dir, root_name)
      entries = collect_entries(root, root_name)
      File.open(dest, "wb") do |file|
        gz = Zlib::GzipWriter.new(file)
        gz.mtime = TAR_MTIME
        entries.each { |entry| write_entry(gz, entry) }
        gz.write("\0" * 1024)
        gz.close
      end
    end

    def collect_entries(root, root_name)
      entries = [directory_entry(root, root_name)]
      walk = lambda do |dir, prefix|
        Dir.children(dir).sort.each do |child|
          path = File.join(dir, child)
          stat = File.lstat(path)
          name = "#{prefix}/#{child}"
          if stat.symlink?
            entries << Entry.new(name: name, path: path, mode: stat.mode & 0o7777, type: "2",
                                 size: 0, linkname: File.readlink(path))
          elsif stat.directory?
            entries << directory_entry(path, name)
            walk.call(path, name)
          elsif stat.file?
            entries << Entry.new(name: name, path: path, mode: stat.mode & 0o7777, type: "0",
                                 size: stat.size, linkname: "")
          else
            raise Error, "unsupported file type in source tree: #{path}"
          end
        end
      end
      walk.call(root, root_name)
      entries
    end

    def directory_entry(path, name)
      Entry.new(name: name, path: path, mode: File.lstat(path).mode & 0o7777, type: "5",
                size: 0, linkname: "")
    end

    def write_entry(io, entry)
      name, prefix = split_ustar_name(entry.name)
      header = Gem::Package::TarHeader.new(
        name: name, prefix: prefix, mode: entry.mode, uid: TAR_UID, gid: TAR_GID,
        size: entry.type == "0" ? entry.size : 0, mtime: TAR_MTIME,
        typeflag: entry.type, linkname: entry.linkname.to_s,
        magic: "ustar", version: "00", uname: "", gname: ""
      )
      io.write(header.to_s)
      return unless entry.type == "0"

      File.open(entry.path, "rb") { |file| IO.copy_stream(file, io) }
      padding = (512 - (entry.size % 512)) % 512
      io.write("\0" * padding) if padding.positive?
    end

    # ustar name/prefix split (name <= 100 bytes, prefix <= 155 bytes).
    def split_ustar_name(name)
      return [name, ""] if name.bytesize <= 100

      parts = name.split("/", -1)
      tail = parts.pop
      prefix = parts.join("/")
      while !parts.empty? && (prefix.bytesize > 155 || tail.empty?)
        tail = "#{parts.pop}/#{tail}"
        prefix = parts.join("/")
      end
      if tail.bytesize > 100 || prefix.empty? || prefix.bytesize > 155
        raise Error, "path too long for a ustar header: #{name} (#{name.bytesize} bytes)"
      end

      [tail, prefix]
    end
  end
end
