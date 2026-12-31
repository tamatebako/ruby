# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Tfs::PatchSelection do
  subject(:selection) { described_class.new(File.join(SPEC_FIXTURES, "patches")) }

  def resolved(version, **scenario)
    selection.for(version, **scenario)
  end

  describe "manifest resolution" do
    it "takes whole-line entries for any patch level of the line" do
      patches = resolved("3.3.3")
      expect(patches.map(&:feature)).to eq(%w[alpha configure_extstatic_darwin dir_c_memfs gnu
                                              gnumakefile_in_pass1_msys gnumakefile_in_pass2_msys
                                              thread_pthread_main_stack_musl dir_c_memfs_msys gamma])
    end

    it "picks the diverged body that covers the requested patch level" do
      expect(resolved("3.3.3").find { |p| p.feature == "gnu" }.name).to eq("gnu_3.patch")
      expect(resolved("3.3.5").find { |p| p.feature == "gnu" }.name).to eq("gnu_3.patch")
      expect(resolved("3.3.7").find { |p| p.feature == "gnu" }.name).to eq("gnu_7.patch")
    end

    it "lets a versioned entry supersede the whole-line entry for that patch level only" do
      expect(resolved("3.3.3").find { |p| p.feature == "alpha" }.name).to eq("alpha.patch")
      alpha = resolved("3.3.7").find { |p| p.feature == "alpha" }
      expect(alpha.name).to eq("alpha_7.patch")
      expect(alpha.version).to eq("7")
      expect(alpha).not_to be_line_wide
    end

    it "adds overlay entries only for their exact version" do
      expect(resolved("3.3.3").map(&:feature)).not_to include("exact_only")
      expect(resolved("3.3.7").map(&:feature)).to include("exact_only")
    end

    it "appends overlay-only features after the base order" do
      expect(resolved("3.3.7").map(&:feature).last).to eq("exact_only")
    end

    it "resolves ../<line>/ references into the referenced line's folder" do
      patches = resolved("3.4.1")
      expect(patches.map(&:feature)).to eq(%w[alpha gamma])
      expect(patches.map(&:path)).to all(include("#{File.join(SPEC_FIXTURES, "patches", "3.3")}/"))
    end

    it "raises for a feature whose versioned entries do not cover the patch level" do
      expect { resolved("8.8.5") }
        .to raise_error(Tfs::PatchSelection::SelectionError, /8\.8\.5.*partial|partial.*8\.8\.5/)
    end

    it "resolves a covered patch level of a versioned-only feature" do
      expect(resolved("8.8.4").map(&:name)).to eq(["partial_4.patch"])
    end

    it "normalizes a prerelease suffix to the line's patch level" do
      patches = resolved("3.3.7-preview1")
      expect(patches.map(&:feature)).to eq(resolved("3.3.7").map(&:feature))
      expect(patches.find { |p| p.feature == "gnu" }.name).to eq("gnu_7.patch")
      expect(patches.find { |p| p.feature == "alpha" }.version).to eq("7")
      expect(patches.map(&:feature)).to include("exact_only")
    end

    it "selects the base patch level for a preview of a new minor's .0" do
      patches = resolved("3.3.3-rc1")
      expect(patches.find { |p| p.feature == "gnu" }.name).to eq("gnu_3.patch")
      expect(patches.map(&:feature)).not_to include("exact_only")
    end

    it "raises for a line without a manifest" do
      expect { resolved("7.7.7") }
        .to raise_error(Tfs::PatchSelection::SelectionError, /patch-7\.7\.yaml/)
    end
  end

  describe "patch metadata" do
    it "exposes feature, version, name and target file" do
      patch = resolved("3.3.3").find { |p| p.feature == "dir_c_memfs" }
      expect(patch.version).to be_nil
      expect(patch).to be_line_wide
      expect(patch.patchlevel).to be_nil
      expect(patch.name).to eq("dir_c_memfs.patch")
      expect(patch.target_file).to eq("dir.c")
    end
  end

  describe "scenario selection" do
    it "drops other platforms' patches on linux-gnu" do
      expect(resolved("3.3.7", platform: "linux-gnu", pass: 2).map(&:feature))
        .to eq(%w[alpha dir_c_memfs gnu gamma exact_only])
    end

    it "keeps darwin patches on darwin" do
      expect(resolved("3.3.7", platform: "darwin", pass: 2).map(&:feature))
        .to eq(%w[alpha configure_extstatic_darwin dir_c_memfs gnu gamma exact_only])
    end

    it "keeps musl patches on linux-musl" do
      expect(resolved("3.3.7", platform: "linux-musl", pass: 2).map(&:feature))
        .to eq(%w[alpha dir_c_memfs gnu thread_pthread_main_stack_musl gamma exact_only])
    end

    it "on msys keeps msys variants and drops neutral variants of the same target" do
      expect(resolved("3.3.7", platform: "msys", pass: 2).map(&:feature))
        .to eq(%w[alpha gnu gnumakefile_in_pass2_msys dir_c_memfs_msys gamma exact_only])
    end

    it "switches the GNUmakefile pass variant" do
      expect(resolved("3.3.7", platform: "msys", pass: 1).map(&:feature))
        .to include("gnumakefile_in_pass1_msys")
    end

    it "rejects an unknown platform" do
      expect { resolved("3.3.7", platform: "solaris") }.to raise_error(ArgumentError, /solaris/)
    end

    describe "the wasm32-wasip1 platform" do
      # A wasi variant pair: dir_c_wasi owns dir.c there and the neutral
      # dir_c is dropped, while the msys/darwin/musl patches stay out.
      def wasi_root
        @wasi_root ||= Dir.mktmpdir.tap do |dir|
          line = File.join(dir, "5.5")
          FileUtils.mkdir_p(line)
          File.write(File.join(line, "patch-5.5.yaml"), <<~YAML)
            version: "5.5"
            patches:
              - feature: dir_c
                file: dir_c.patch
              - feature: dir_c_wasi
                file: dir_c_wasi.patch
              - feature: dir_c_msys
                file: dir_c_msys.patch
              - feature: io_c
                file: io_c.patch
              - feature: thread_musl
                file: thread_musl.patch
              - feature: win_darwin
                file: win_darwin.patch
          YAML
          { "dir_c.patch" => "dir.c", "dir_c_wasi.patch" => "dir.c", "dir_c_msys.patch" => "dir.c",
            "io_c.patch" => "io.c", "thread_musl.patch" => "thread.c", "win_darwin.patch" => "win.c" }.each do |file, target|
            File.write(File.join(line, file), "+++ b/#{target}\n")
          end
        end
      end

      after { FileUtils.remove_entry(@wasi_root) if @wasi_root }

      it "keeps the _wasi variant, drops the neutral variant of the same target and other platforms' patches" do
        patches = described_class.new(wasi_root).for("5.5.1", platform: "wasm32-wasip1", pass: 2)
        expect(patches.map(&:feature)).to eq(%w[dir_c_wasi io_c])
      end

      it "keeps the neutral variant on linux-gnu" do
        patches = described_class.new(wasi_root).for("5.5.1", platform: "linux-gnu", pass: 2)
        expect(patches.map(&:feature)).to eq(%w[dir_c io_c])
      end
    end

    it "rejects an unknown pass" do
      expect { resolved("3.3.7", pass: 3) }.to raise_error(ArgumentError, /pass/)
    end
  end
end
