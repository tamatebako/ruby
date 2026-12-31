# tamatebako/ruby — canonical tebako patches for upstream ruby

This repository carries the tebako gem's ruby build patches as canonical,
machine-verified unified-diff `.patch` files. They were generated
mechanically from the gem's string-substitution patch maps
(`lib/tebako/packager/*.rb`, tebako-chainwt @ main): each substitution was
applied with Ruby's `String#sub!` (literal, first occurrence) to the pristine
upstream file extracted from the official ruby tarballs (see
`versions.yml`), and the result was diffed with `git diff --no-index`. No
diff was hand-written.

## Layout

Per-line folders with YAML manifests:

- `patches/<major.minor>/` — one folder per supported ruby line
  (`3.1`, `3.2`, `3.3`, `3.4`, `4.0`, `4.1`). A line's folder holds **only** that
  line's own (diverged) patch files plus its manifest(s): the base
  `patch-<line>.yaml` and, where a feature applies to one exact patch
  release only, an overlay `patch-<line>.<patch>.yaml` (currently
  `patch-3.2.7.yaml` and `patch-3.3.7.yaml` for the `ruby3x7`-gated
  onigmo/winmain fixes).
- **Home-line rule:** a patch body shared by several lines lives once, in
  the oldest line it applies to (its *home line*); other lines' manifests
  reference it by relative path (`../<home-line>/<file>.patch`) — never
  duplicated. Looking at one line's folder you see only its own files and
  the manifest listing which older-line patches it pulls in (limited
  information exposure).
- `schema/` — JSON Schemas: `versions.schema.yml` for `versions.yml`,
  `patches.schema.yml` for every `patch-*.yaml` manifest. CI validates
  all manifests against them before use (`tools/validate_manifests`).
- `versions.yml` — every supported ruby version with its official tarball
  URL, sha256 (mirroring the gem's `RUBY_VERSIONS`), major.minor line, and
  the platform `scenarios` it ships src releases for (subset of
  `linux-gnu`/`linux-musl`/`msys`/`wasm32-wasip1`, absent means linux-gnu
  only; verified apply-clean per version).

Patches are grouped by feature family rather than by build phase; the
`# X-Redesign: modern-api` header note still marks the io-routing family
(memfs `tebako_*` shims, legacy API flagged for redesign): `main.c`,
`io.c`, `dir.c`, `file.c`, `util.c`, `dln.c`, `prism_compile.c`, `ruby.c`,
`win32/file.c`, `win32/win32.c` getcwd, `tool/mkconfig.rb`.
Everything else (link rules, toolchain compatibility,
rubygems) is build-config.

## Naming

Real patch files: `<feature>[_<patch_version>].patch` — snake_case
throughout (features and file names). The `_<patch_version>` suffix marks
content tied to specific patch version(s) of its home line (e.g.
`gnumakefile_in_pass1_msys_4.patch` covers 3.2.4-3.2.6,
`gnumakefile_in_pass1_msys_7.patch` covers 3.2.7); whole-line bodies carry
no suffix.

Feature suffixes encode the build scenario: terminal `_msys` / `_darwin` /
`_musl` / `_wasi` platform markers, and `_pass1` / `_pass2` where
`cygwin/GNUmakefile.in` differs between the toolchain and the final build.
A feature without a platform marker is platform-independent, or — when it
shares its target file with a platform-marked feature — the complementary
variant for the other platforms (e.g. `dir_c_memfs` vs `dir_c_memfs_msys`,
`dir_c_memfs` vs `dir_c_memfs_wasi`).

## Manifests and resolution

Manifest schema (`schema/patches.schema.yml`): `version: "<line>"` plus a
`patches:` **array** of entries (ordered; entries apply in listed order).
Each entry: `feature: <snake_case>`, `file: <path>` (local or
`../<line>/...`), and optionally `version: "<patch>"`. An overlay entry
may also carry `until: "<patch>"`: the release monitor carries the entry
forward up to that patch level inclusive, then drops it — the model for a
feature that ends mid-line (e.g. upstream absorbed the fix).

Resolution for ruby **X.Y.Z** (`Tfs::PatchSelection`):

1. Read `patches/X.Y/patch-X.Y.yaml`, then overlay
   `patches/X.Y/patch-X.Y.Z.yaml` if present — the overlay wins per
   feature (replaced features keep their base position; overlay-only
   features append). A prerelease suffix is normalized away before the
   patch level is read (`4.1.0-preview2` selects line `4.1`, patchlevel
   `0`, the same set as `4.1.0`).
2. Take whole-line entries plus entries with `version: "<Z>"`; a
   versioned entry supersedes its feature's whole-line entry for that Z
   only.
3. A feature whose entries are all versioned and do not cover Z is an
   explicit error (`SelectionError`), never silent. Exact-release-only
   features therefore live in overlays, not in the base manifest.

## Verification

Ruby 4.1's line folder is pre-seeded ahead of the 4.1.0 final release and
was verified against the official **4.1.0-preview2** tarball: every patch
applies cleanly per scenario (linux-gnu, linux-musl, msys pass 1/2, darwin),
and the patched C translation units compile (`tools/compile_smoke`-equivalent
runs on darwin and msys pass 1/2). The 4.0 line remains unchanged.

Every patch passes `git apply --check` against the pristine extracted tree of
**every** tarball whose major.minor line its filename claims (617 patch×version
checks, including the config.status checks below; additionally, every patch's
applied result was verified byte-identical to the gem's own `String#sub!`
transformation). A patch that did not apply to a whole line was narrowed to
the exact `-<patchlevel>-` releases it applies to; a substitution whose
pattern is absent upstream produces no patch at all (see "Drops and no-ops").

Exception: `config.status` is a *generated* file and is not shipped in the
tarballs. The `config-status-mainlibs-darwin` patches were generated against
and verified with `git apply --check` on `config.status` files produced by a
default `./configure` of each claimed version on macOS (arm64). Context lines
may differ on hosts with different configure flags or platforms.

## The wasm32-wasip1 scenario

A version that ships `wasm32-wasip1` in its `scenarios` produces
`tfs-ruby-<version>-src-wasm32-wasip1.tar.gz` — the patched source tree
the runtime factory builds the portable interpreter module from.
Currently opted in: the 4.0 line tip (`4.0.10`). The 4.1 line stays out
until its `dump_ast` route exists: 4.1 generates `.rbinc` files through a
C `dump_ast` tool (`tool/dump_ast.c`), and configure's cross-compiling
branch picks the cross-built binary (`./dump_ast`) unless a host-built one
is supplied with `--with-dump-ast=` (ruby.wasm supplies one from its
baseruby build); the wasm compile-smoke leg fails at `io.rbinc`
generation until that route is wired.
Upstream ruby carries the WASI port (since 3.2: `wasm/` runtime files,
`configure`'s `wasi*` host branch, `wasm/GNUmakefile.in`), so the scenario
adds no port patches — it selects the patches that compile for the target
and pins the toolchain the target needs.

**Toolchain.** `ci/wasm-toolchain.sh <dir>` installs and sha256-verifies
the two pins: wasi-sdk **35.0** (clang 23.1.6, default target
`wasm32-unknown-wasip1`) and binaryen **version_134.a** (`wasm-opt` —
ruby's `tool/m4/ruby_wasm_tools.m4` makes it a configure requirement).
Ruby's own wasm prerequisite on top of that is a baseruby of the **same
version** as the target (ruby's `wasm/README.md`); the CI smoke legs
install it with `ruby/setup-ruby`. Configure runs as
`--host=wasm32-wasip1 --with-static-linked-ext` (wasi has no dynamic
loading).

**Patch selection.** `wasm32-wasip1` is the `wasi` platform tag: the
`_msys` / `_darwin` / `_musl` patches stay out, the neutral patches land,
and a `_wasi` patch owns its target file — the neutral variant of that
file is dropped (the same variant-pair rule msys has). Today the only
variant pair is `dir_c_memfs` / `dir_c_memfs_wasi`: wasi-libc declares
`struct dirent`'s `d_name` as a flexible array member (`char d_name[]`),
so the base body's `sizeof(tfs_dirent.d_name)` does not compile for the
wasi target.

**What the tree carries.** The same patched tree as the other scenarios
(so the same `tebako-mount-root` manifest value, `/__tfs__`), including
the c_api-routing patches (io.c, dir.c, file.c, ruby.c, prism_compile.c,
main.c, dln.c, process.c, `template/Makefile.in`'s `@TEBAKO_MLIBS@`
placeholder). The compile gate compiles every patched translation unit
for the wasi target against the `ci/include` c_api stubs.

**Preview1 boundaries** the runtime side inherits: no sockets, no
threads, no process spawn; native extensions only through
`--with-static-linked-ext` with libraries cross-built for wasi (zlib,
openssl and libyaml are not provided by wasi-libc — the curated
`--with-ext` list a build uses decides).

## Reproducible tarballs

Every tarball this repo ships or rolls for a chain — the release assets
(`_release-line.yml`), the spec-22 chain mirrors (`ci/spec22/`,
`ci/spec22-gems/`) — is packed with **all tar metadata clamped**
(`tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner`; the gzip
header is already MTIME=0 through the pipe). The tarball sha256 is
content-addressed: identical patched trees MUST package to identical bytes.

Downstream consumers key their build caches and their platform-skip
decisions on that sha256 (the consumer-side owner of that architecture is
`tamatebako/tebako-runtime-ruby`, `docs/build-chain.md`). A plain
`tar -czf` stamps checkout-time mtimes and readdir member order, so the
same content rolls to a different sha on every run — cold-caching every
downstream build leg for changes that touched nothing it reads. Never
reintroduce one, and never add timestamps, absolute paths, or host
identifiers to anything `tools/apply` writes into the tree. The local
harness scripts tolerate bsdtar (macOS) without the clamp flags: their
mirror is single-machine scratch consumed in the same run.
`tools/preview_rehearsal` packs in pure Ruby with the same clamped
metadata (sorted members, mtime 0, numeric uid/gid 0, gzip mtime 0), so
its rehearsal mirror is byte-reproducible on hosts without GNU tar.

## Provenance ledger

The authoritative provenance of a runtime build input is the tarball's
**content digest** (tebako-runtime-ruby records it as
`built_from.sources[].sha256`). A release *name* is only fetch metadata:
the rolling releases re-roll a version's tarball whenever its line's
patches move, and a deleted release leaves a recorded name dangling — so
the digest is what must be verifiable after the fact.

Every release also carries **each tarball's own write-once `<tarball>.sha256`
sidecar** (`sha256sum <tarball>` — the trust anchor the runtime factory
verifies downloads against). There is no `SHA256SUMS` monolith: the
checksum index IS the set of sidecars the release publishes, so there is
no shared file to write, finalize, or recreate (tamatebako/tebako#1323).

Every release therefore carries **`provenance.yaml`** too: the cumulative,
append-only ledger of every `(asset, sha256)` pair this factory has ever
published, each with the release that first carried those bytes
(`Tfs::Provenance`, built by `tools/provenance --build --sidecars dist` in
release-src's publish job from that release's sidecars). Two publish-gate
assertions make the invariant loud:

- **append-only** — the previous release's ledger must be an exact prefix
  of the new one: a re-rolled tarball appends an entry; a published digest
  is never dropped, reordered, or re-attributed;
- **completeness** — every asset of the release being published is
  recorded.

Either failure fails the publish with a named error. The ledger chains
through the newest existing release (bootstrapped from every published
release's own index — its `provenance.yaml`, else its per-asset sidecars,
else the legacy `SHA256SUMS` of a pre-sidecar release — while none carries
one): **never delete factory releases** — deleting the newest one breaks
the chain and blocks the next publish.

Audit any recorded digest against the ledger (a runtime manifest's
`built_from.sources[].sha256` resolves against the `provenance.yaml` of
its own `built_from.release`, or of the newest release — the ledger only
ever grows):

```
tools/provenance --verify <sha256>                      # newest release's ledger
tools/provenance --verify <sha256> --ledger <file>      # offline / pinned ledger
```

An attested digest prints its asset and first-publishing release; an
unattested one is a named error, exit 1 — loud, never a silent dangle.


## Placeholders

The gem computes the tebako static library list (`MAINLIBS`) dynamically per
packaging host. Canonical patches carry the literal placeholder
`@TEBAKO_MLIBS@`, which the consumer substitutes at packaging time (gem:
`PatchLibraries.mlibs`).

## Drops and no-ops

- `tool/rbinstall.rb` (`next if files.empty?`): pattern absent in every
  supported version (the gem's own comment already suspected this) — no patch
  emitted.
- `config.status` MAINLIBS, linux and msys variants: not emitted — a real
  linux/msys `config.status` cannot be produced on the generation host, and
  hand-writing the diff is disallowed. Source literals:
  `patch_buildsystem.rb#get_config_status_patch`.
- `RubygemsUpdatePatch` (rubygems repatch after `gem update --system`):
  targets the *installed* rubygems tree (version depends on the update, not
  on the ruby tarball) — covered by the same substitutions as the pass1
  rubygems patches against the ruby source tree.
- Faithful partial no-ops kept as-is (the gem's `sub!` silently no-ops too;
  patches contain only the hunks that match): `DIR_C_BASE_PATCH`'s
  `plain = 1` substitution matches only ruby 3.1; the `win32/win32.c` tebako
  include anchor (`_MSC_VER <= 1200`) is gone in ruby 4.0;
  `ext/io/console/win32_vk.inc` was fixed upstream in ruby 3.4+.
- Dead gem code: `FILE_C_MSYS_PATCH` (msys `File#flock` returning ENOTSUP
  for memfs fds) was never referenced by the gem; it is re-implemented with
  corrected semantics in the `_WIN32` branch of
  `file_c_tebako_includes.patch` (`tfs_flock`: locks on memfs fds
  no-op-succeed, matching the POSIX fcntl-lock shim semantics — roadmap
  item 18). `LINUX_PATCHES` (`ext/extmk.rb`) stays unconverted (defined but
  never referenced).

## Tooling (`tools/`)

Thin executables over the model classes in `tools/lib/tfs/`
(`Tfs::Versions`, `Tfs::PatchManifest`, `Tfs::PatchSelection`,
`Tfs::SchemaLint`, `Tfs::SourcePrep`, `Tfs::ReleaseDiff`, `Tfs::BuildPlan`,
`Tfs::ReleaseCopier`; namespace parent `tools/lib/tfs.rb`
wires children with `autoload`):

- `tools/versions [--scenarios]` — prints versions.yml as a GitHub Actions
  matrix document. Default: the version list (one CI lane per version).
  `--scenarios`: the flat (version × scenario build) release matrix — one
  row per coherent build (`linux-gnu` unsuffixed for back-compat, musl at
  pass 2 since only the msys GNUmakefile features are pass-sensitive, msys
  expanded to its pass1/pass2 pair).
- `tools/validate_manifests` — validates versions.yml and every
  `patch-*.yaml` against `schema/`; run in CI before the manifests are used.
- `tools/lint <version>` — fetches the official tarball (sha256-verified,
  cached in `.cache/tarballs`, override with `TFS_CACHE_DIR`), extracts it,
  and runs `git apply --check` for every patch resolved from the line's
  manifest set (each patch checked independently). Fails named:
  `FAIL <version> <patch>`.
- `tools/apply <version> [outdir] [--platform NAME] [--pass 1|2]` — emits
  `<outdir>/tfs-ruby-<version>-src`, the pristine tree with the version's
  patch set applied for **one coherent build scenario**. The full manifest
  set is not co-applicable to a single tree (platform-variant pairs such as
  `dir_c_memfs` / `dir_c_memfs_msys` target the same lines, and
  `cygwin/GNUmakefile.in` has alternative pass1/pass2 patches), so apply
  narrows the set: `--platform` (`linux-gnu`/`linux-musl`/`darwin`/`msys`,
  default: host) drops other platforms' patches and, on msys, the neutral
  variants of msys-patched files; `--pass` (default 2, final build) selects
  the GNUmakefile variant. A patch whose target is absent from the pristine
  tree (`config.status`, generated by ./configure) is deferred with a note;
  any other failure raises, naming version and patch.
- `tools/monitor --detect | --onboard <version>` — the release monitor.
  `Tfs::RubyReleases` parses the official ruby-lang.org releases table
  (version + official tarball URL per row, stable and prerelease rows
  alike) and diffs against versions.yml (newer patch releases of tracked
  lines; the latest **stable** release of an untracked line inside the
  support window; prerelease rows are parsed and reachable via `entry`
  for explicit preview use, but `new_versions` never proposes them, so
  the monitor never auto-onboards a preview).
  `Tfs::Onboarder` then onboards one release end-to-end: pins it into
  versions.yml (official URL + sha256 of the fetched tarball), seeds a
  manifest for a new line from the nearest existing line, extends
  complete-partition families to the new patch level, carries the line's
  overlay forward (entries bounded by `until:` are dropped past their
  bound, with the bound preserved across carries), and lints the whole
  set with `git apply --check`
  against the sha256-verified tarball. On any failure every touched file
  is restored — nothing is released silently.
- `tools/preview_rehearsal <version> --tarball PATH|URL --sha256 HEX
  --output DIR [--scenarios ...]` — the pre-release rehearsal (see
  "Preview rehearsal" below).
- `tools/smoke_matrix <release-tag>` — prints the release-src
  compile-smoke matrix: one leg per (changed patch line × scenario) using
  the newest version of each line whose `patches/<line>/` folder changed
  since the previous release tag (all lines when there is none). The
  scenario universe is the version's shipped scenarios plus the
  smoke-only `darwin` leg — no darwin tarball ships, but a darwin tree
  exists for every version (the base selection plus the `_darwin`
  features), and its hunks compile nowhere else in the gate.
- `tools/build_matrix <release-tag> [--build|--copies|--previous-tag]` —
  prints release-src's diff-aware build plan (fault isolation: a per-line
  patch change re-spends only that line). Over the same `Tfs::ReleaseDiff`
  previous-tag base the smoke gate uses: **build** legs are the versions of
  changed patch lines, every version on a shared tooling change (`tools/`,
  `ci/`, `schema/` or any unattributable path — fail closed), and versions
  whose versions.yml entry is new or moved; **copies** legs are the
  remaining versions, carried forward from the previous release.
- `tools/copy_asset <previous-tag> <asset> <dest-dir>` — the carry-forward
  half of the plan: downloads one asset from the previous release,
  sha256-verifies the bytes against the asset's own published
  `<asset>.sha256` sidecar (the legacy `SHA256SUMS` only for a pre-sidecar
  release where the sidecar 404s; `Tfs::ReleaseCopier`), and restages the
  write-once `<asset>.sha256` next to it for the publish job. A failed
  verification is a named error and deletes the download — a bad copy
  never ships.
- `tools/compile_smoke <version> [outdir] [--platform NAME] [--pass 1|2]` —
  the release-src compile gate. Applies the version's patch set for one
  scenario, configures the tree, and compiles every translation unit the
  selected patches touch (`make <obj>` per patched `.c`; sources that are
  `#include`d into another TU — `thread_pthread.c`, `thread_win32.c`,
  `prism_compile.c` — are compiled through their including object). The
  patched TUs resolve the tebako memfs headers from the vendored
  compile-smoke stubs in `ci/include` (they declare exactly the c_api
  surface the patches use, mirroring the real libtfs headers). Toolchains:
  linux-gnu native cc, linux-musl `musl-gcc`, msys the
  `x86_64-w64-mingw32` cross gcc, wasm32-wasip1 the wasi-sdk clang from
  `WASI_SDK_PATH` with `wasm-opt` on PATH (ci/wasm-toolchain.sh installs
  both; configure refuses without them) — pinned as `CC`, never
  configure's host-cc fallback (a host tree leaves `_WIN32` undefined and
  the windows half of the patch set uncompiled); a missing cross compiler
  is a named error, not a silent host-tree smoke. Fails named:
  `FAIL <version> (<platform>): <objects> did not compile`.
- `tools/provenance --build | --verify` — the src-tarball provenance
  ledger (see "Provenance ledger"). `--build --sidecars <dir>` (release-src's
  publish job; `Tfs::ProvenanceFeed` over the releases API) assembles the
  release's entries from its per-asset `<asset>.sha256` sidecars and chains
  the `provenance.yaml` from the newest existing release's ledger — or
  bootstraps it from every published release's own index when none carries
  one — asserting append-only + completeness before the release is created.
  `--verify <sha256>` is the audit lookup: resolves a digest to its asset
  and first-publishing release, or fails named when unattested.

CI: `.github/workflows/lint-patches.yml` lints every version on a matrix
generated from versions.yml, then runs the same compile gate at change
time (`tools/smoke_matrix` diffed previous-release-tag..HEAD — exactly
the lines whose patch sets changed get legs; darwin legs run on
`macos-latest`, everything else on `ubuntu-latest`);
`.github/workflows/release-src.yml` (tags
`v*` + manual dispatch) builds the per-scenario
`tfs-ruby-<version>-src[-<scenario>].tar.gz` assets **diff-aware**
(`tools/build_matrix`): only versions of changed patch lines compile —
plus every version on a shared tooling change and versions whose
versions.yml entry is new or moved — while unchanged versions are carried
forward from the previous release as sha256-verified copies
(`tools/copy_asset`), so the release's asset set stays complete
(`linux-gnu` stays the unsuffixed back-compat asset; msys ships
`-msys-pass1`/`-msys-pass2`). Built artifacts are verified against the
apply output, and the tarballs plus each tarball's write-once `.sha256`
sidecar plus the publish-gated `provenance.yaml` ledger (see "Provenance
ledger") are published to the release. Publish is gated on the
compile-smoke matrix (roadmap 17.0; the
v0.2.8 lesson — a patch release shipped apply-clean but uncompilable and
broke every linux runtime leg): one representative leg per changed patch
line × scenario (newest version of the line), each compiling the patched
translation units far enough to catch a broken shim — no full runtime
build; the smoke-only darwin leg runs on `macos-latest`, the rest on
`ubuntu-latest`. `.github/workflows/release-monitor.yml`
(daily 06:17 UTC + manual dispatch) detects new official ruby releases and
onboards each on its own lane: a clean onboard opens an
"Onboard ruby X.Y.Z" pull request (peter-evans/create-pull-request), a
failing one files an issue naming the version and the failing patches,
with each patch's git apply hunk output. Optionally (repo variable
`RELEASE_MONITOR_DISPATCH=true` + `TEBAKO_DISPATCH_TOKEN` secret) a clean
onboard fires a `repository_dispatch` (event `tebako release`) to
tamatebako/tebako-runtime-ruby.
`.github/workflows/runtime-pin-bump.yml` closes the loop: on every
successful release-src publish (workflow_run) it reads the published tag
from the run's `release-tag` artifact and fires a `repository_dispatch`
(event `tfs-ruby-src-release`, `TEBAKO_CI_PAT_TOKEN` secret) to
tamatebako/tebako-runtime-ruby, which opens a pull request bumping its
`DEFAULT_RELEASE` pin to that tag.

Specs (`bundle exec rspec`): manifest parsing, selection/supersede/scenario
logic, and apply correctness against tiny local fixtures (no network).

## Preview rehearsal

The daily monitor onboards stable releases only. Before a new ruby line
goes stable — for example ruby 4.1.0-preview2 — rehearse the patch set
end-to-end with `tools/preview_rehearsal`:

```sh
tools/preview_rehearsal 4.1.0-preview2 \
  --tarball /path/to/ruby-4.1.0-preview2.tar.gz \
  --sha256 <sha256 of the official tarball> \
  --output /tmp/ruby-preview-mirror
```

`--tarball` accepts a local path or an `https://` URL (the local path is
sha256-verified before use; a URL is fetched and verified). The tool pins
the version into a **temporary** versions manifest — the repository's
`versions.yml` is never modified — then:

1. runs the apply-clean lint over every patch selected for the line
   (the same `git apply --check` check as `tools/lint`, printing `OK
   <version> (<n> patches apply cleanly)`);
2. stages the patched source tree for each requested scenario
   (`--scenarios linux-gnu,linux-musl,msys`; default `linux-gnu`, the
   unsuffixed base asset macOS also consumes);
3. emits the release-shaped `tfs-ruby-<version>-src[-<scenario>].tar.gz`
   asset(s) plus each asset's write-once `.sha256` sidecar into `--output`
   (msys emits its `-msys-pass1`/`-msys-pass2` pair). Tarballs are packed
   deterministically (sorted members, mtime 0, numeric root ownership,
   gzip mtime 0), so identical patched trees roll to identical bytes on
   macOS and Linux.

The output directory is a local mirror the runtime factory consumes
directly with `--src-mirror file:///tmp/ruby-preview-mirror` (see
`tamatebako/tebako-runtime-ruby`'s README), where the built pair is then
boot-smoked. The rehearsal proves that the line's manifest selection
normalizes a prerelease name to the right patch level, every selected
patch applies cleanly to the official preview source, and the emitted
release-shaped tarball is digest-verifiable and reproducible.

Release day is unchanged: the stable version still enters through the
daily release monitor (`tools/monitor --onboard <version>`), which pins
`versions.yml`, seeds/extends manifests and opens the onboarding pull
request. Preview names are accepted by `Tfs::Versions` and
`schema/versions.schema.yml` for rehearsal/testing, and prerelease rows
are parsed by `Tfs::RubyReleases#entry` for explicit use, while
`new_versions` proposes stable releases only.

## Regeneration


Patches were produced by a script that loads the real gem patch classes
(read-only), applies each map to the pristine files of every supported
version, groups versions by identical diff body, and emits line-wide or
per-release files accordingly. Each patch header cites the gem source
constant/method and restates the gem's rationale comment.
