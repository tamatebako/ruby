#!/usr/bin/env bash
# ci/wasm-toolchain.sh <destdir>
#
# Installs the wasm32-wasip1 build toolchain the wasm scenario's legs
# pin, into <destdir>:
#
#   <destdir>/wasi-sdk   the WASI SDK release tarball (clang/llvm-ar/...)
#   <destdir>/binaryen   wasm-opt (ruby's wasi configure REQUIRES it —
#                        tool/m4/ruby_wasm_tools.m4 errors without it)
#
# Both versions are pins, never "latest": a wasm source tree's tarball is
# a function of its patches only, but the compile-smoke leg's verdict
# depends on the compiler that compiled it. The sha256 pins below are the
# published release tarballs' digests. Prints the environment the caller
# exports (WASI_SDK_PATH, PATH) and writes it to <destdir>/env.sh.
#
# Ruby's own wasm prerequisite beyond this script is a baseruby of the
# SAME version as the target (ruby's wasm/README.md) — the smoke leg
# installs it with ruby/setup-ruby and passes it via --with-baseruby.
set -euo pipefail

dest="${1:?usage: ci/wasm-toolchain.sh <destdir>}"
mkdir -p "$dest"

wasi_sdk_version="35.0"
wasi_sdk_major="35"
binaryen_version="134.a"

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    platform="x86_64-linux"
    wasi_sdk_sha="92848e3c1e3ba924d88489232ab916af7e7ff143ae9dd5f0e437ee0ba4e88d72"
    binaryen_sha="1d36402f83ccef82f7d53ed5cc4a1f55b73b4e9e141e469397cdcdc33d46f6dd"
    ;;
  Darwin-arm64)
    platform="arm64-macos"
    wasi_sdk_sha="257b6c4cf1fa06006418c59e7c53a5ccf7d7020a8f18698ddef5550c17db3109"
    binaryen_sha="59b85a599916ea2956cf2cd83d7daf26911b3aa695c2102bb1daf39b818d732c"
    ;;
  *)
    echo "ci/wasm-toolchain.sh: unsupported host $(uname -s)/$(uname -m) (pins cover Linux-x86_64 and Darwin-arm64)" >&2
    exit 1
    ;;
esac

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

fetch_verified() {
  url="$1"
  dest_file="$2"
  want="$3"
  if [ ! -f "$dest_file" ] || [ "$(sha256_of "$dest_file")" != "$want" ]; then
    curl -fsSL -o "$dest_file" "$url"
  fi
  got="$(sha256_of "$dest_file")"
  if [ "$got" != "$want" ]; then
    echo "ci/wasm-toolchain.sh: sha256 mismatch for $url (want $want, got $got)" >&2
    rm -f "$dest_file"
    exit 1
  fi
}

wasi_tar="$dest/wasi-sdk-${wasi_sdk_version}-${platform}.tar.gz"
fetch_verified \
  "https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-${wasi_sdk_major}/wasi-sdk-${wasi_sdk_version}-${platform}.tar.gz" \
  "$wasi_tar" "$wasi_sdk_sha"
if [ ! -x "$dest/wasi-sdk/bin/clang" ]; then
  rm -rf "$dest/wasi-sdk"
  mkdir -p "$dest/wasi-sdk"
  tar -xzf "$wasi_tar" -C "$dest/wasi-sdk" --strip-components=1
fi

binaryen_tar="$dest/binaryen-version_${binaryen_version}-${platform}.tar.gz"
fetch_verified \
  "https://github.com/WebAssembly/binaryen/releases/download/version_${binaryen_version}/binaryen-version_${binaryen_version}-${platform}.tar.gz" \
  "$binaryen_tar" "$binaryen_sha"
if [ ! -x "$dest/binaryen/bin/wasm-opt" ]; then
  rm -rf "$dest/binaryen"
  mkdir -p "$dest/binaryen"
  tar -xzf "$binaryen_tar" -C "$dest/binaryen" --strip-components=1
fi

cat > "$dest/env.sh" <<EOF
export WASI_SDK_PATH="$dest/wasi-sdk"
export PATH="$dest/binaryen/bin:\$PATH"
EOF
cat "$dest/env.sh"
