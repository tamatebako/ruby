# frozen_string_literal: true

require "yaml"

module Tfs
  # Reads versions.yml: the manifest of supported upstream ruby versions.
  # Exposes each version's url / sha256 / line through Entry value objects.
  # A version's +scenarios+ declare which platform scenarios it ships
  # patched-source releases for (subset of SCENARIOS; absent means the
  # linux-gnu scenario only, which is also the unsuffixed back-compat
  # asset and therefore mandatory in every list).
  class Versions
    # One supported ruby version.
    class Entry
      def initialize(name:, url:, sha256:, line:, scenarios:)
        @name = name
        @url = url
        @sha256 = sha256
        @line = line
        @scenarios = scenarios
      end

      attr_reader :name, :url, :sha256, :line, :scenarios

      def tarball_name
        "ruby-#{name}.tar.gz"
      end

      def src_tree_name
        "tfs-ruby-#{name}-src"
      end
    end

    DEFAULT_PATH = File.expand_path("../../../versions.yml", __dir__).freeze
    # A release name: stable x.y.z or a prerelease x.y.z-suffix (e.g.
    # 4.1.0-preview2, 4.1.0-rc1). Prereleases are never auto-onboarded into
    # versions.yml by the monitor; the grammar exists for explicit preview
    # rehearsal and parsing.
    NAME_FORMAT = /\A\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:\.[0-9A-Za-z]+)*)?\z/.freeze
    STABLE_NAME_FORMAT = /\A\d+\.\d+\.\d+\z/.freeze
    NAME_PARTS = /\A(?<line>\d+\.\d+)\.(?<patchlevel>\d+)(?:-[0-9A-Za-z]+(?:\.[0-9A-Za-z]+)*)?\z/.freeze
    LINE_FORMAT = /\A\d+\.\d+\z/.freeze
    SHA256_FORMAT = /\A[0-9a-f]{64}\z/.freeze

    class << self
      # Splits a version name into [line, patchlevel], stripping any
      # prerelease suffix: "4.1.0-preview2" => ["4.1", "0"].
      def split_name(name)
        match = NAME_PARTS.match(name.to_s)
        raise ArgumentError, "malformed ruby version name #{name.inspect}" if match.nil?

        [match[:line], match[:patchlevel]]
      end

      def stable_name?(name)
        STABLE_NAME_FORMAT.match?(name.to_s)
      end
    end

    # Platform scenarios a version may ship, in canonical order. The
    # wasm32-wasip1 scenario is the portable interpreter build's patched
    # source tree (upstream ruby's wasi port: wasi-sdk + binaryen + a
    # same-version baseruby; the _wasi patch variants are its own).
    SCENARIOS = %w[linux-gnu linux-musl msys wasm32-wasip1].freeze
    DEFAULT_SCENARIOS = %w[linux-gnu].freeze

    # Compile-smoke-only platforms: no src tarball ships for them (the
    # darwin tree is the base selection plus the _darwin features), but
    # without a smoke leg of their own their hunks compile nowhere in
    # the gate. The smoke plan's universe is SCENARIOS +
    # SMOKE_ONLY_SCENARIOS; the build plan's stays SCENARIOS.
    SMOKE_ONLY_SCENARIOS = %w[darwin].freeze

    # scenario => release build rows (platform / GNUmakefile pass / asset
    # suffix). The msys two-pass GNUmakefile flow needs both trees; musl
    # is pass-invariant (only the msys-suffixed gnumakefile features carry
    # a pass) and ships at pass 2, the final build.
    SCENARIO_BUILDS = {
      "linux-gnu" => [{ platform: "linux-gnu", pass: 2, suffix: "" }].freeze,
      "linux-musl" => [{ platform: "linux-musl", pass: 2, suffix: "-linux-musl" }].freeze,
      "msys" => [
        { platform: "msys", pass: 1, suffix: "-msys-pass1" },
        { platform: "msys", pass: 2, suffix: "-msys-pass2" }
      ].freeze,
      "wasm32-wasip1" => [{ platform: "wasm32-wasip1", pass: 2, suffix: "-wasm32-wasip1" }].freeze
    }.freeze

    include Enumerable

    def initialize(manifest_path = DEFAULT_PATH)
      @entries = parse(manifest_path)
    end

    def each(&block)
      return enum_for(:each) unless block

      @entries.each(&block)
    end

    def names
      @entries.map(&:name)
    end

    def fetch(name)
      entry = @entries.find { |candidate| candidate.name == name }
      raise KeyError, "unknown ruby version #{name.inspect} (not in versions.yml)" if entry.nil?

      entry
    end

    # The flat (version x scenario build) release matrix: one row per
    # coherent build, e.g. {version: "3.3.7", platform: "msys", pass: 1,
    # suffix: "-msys-pass1"}. Consumed by tools/versions --scenarios.
    def builds
      @entries.flat_map do |entry|
        entry.scenarios.flat_map do |scenario|
          SCENARIO_BUILDS.fetch(scenario).map { |build| { version: entry.name, **build } }
        end
      end
    end

    private

    def parse(manifest_path)
      document = YAML.safe_load_file(manifest_path)
      mapping = document.is_a?(Hash) ? document["versions"] : nil
      raise ArgumentError, "#{manifest_path}: expected a top-level 'versions' mapping" unless mapping.is_a?(Hash)

      mapping.map { |name, data| entry(name, data, manifest_path) }
    end

    def entry(name, data, manifest_path)
      unless data.is_a?(Hash)
        raise ArgumentError, "#{manifest_path}: version #{name.inspect} must map url/sha256/line"
      end

      url = data["url"]
      sha256 = data["sha256"]
      line = data["line"]
      scenarios = data.fetch("scenarios", DEFAULT_SCENARIOS)
      validate!(manifest_path, name, url, sha256, line, scenarios)
      Entry.new(name: name, url: url, sha256: sha256, line: line, scenarios: scenarios)
    end

    def validate!(manifest_path, name, url, sha256, line, scenarios)
      unknown = scenarios.is_a?(Array) ? scenarios - SCENARIOS : []
      problem =
        if !name.is_a?(String) || !NAME_FORMAT.match?(name) then "name must look like '3.3.7' or '4.1.0-preview2'"
        elsif !url.is_a?(String) || url.empty? then "url missing"
        elsif !sha256.is_a?(String) || !SHA256_FORMAT.match?(sha256) then "sha256 must be 64 hex chars"
        elsif !line.is_a?(String) || !LINE_FORMAT.match?(line) then "line must look like '3.3'"
        elsif !scenarios.is_a?(Array) || scenarios.empty? then "scenarios must be a non-empty array"
        elsif unknown.any? then "unknown scenarios #{unknown.inspect} (known: #{SCENARIOS.join(', ')})"
        elsif scenarios.uniq.size != scenarios.size then "scenarios must not repeat"
        elsif !scenarios.include?("linux-gnu") then "scenarios must include linux-gnu (unsuffixed back-compat asset)"
        end
      raise ArgumentError, "#{manifest_path}: version #{name.inspect}: #{problem}" if problem
    end
  end
end
