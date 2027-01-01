#!/usr/bin/env bash
# Builds the Rust engine for the Android TV app. Gradle runs this.
#   scripts/build-android-engine.sh <output folder> <abi>...     (abi "host" is this computer, for tests)
set -euo pipefail
cd "$(dirname "$0")/../android/engine"
out=$1; shift
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}
ndk=${ANDROID_NDK_HOME:-$(ls -d "$sdk"/ndk/* 2>/dev/null | sort -V | tail -1)}
bin=$(ls -d "$ndk"/toolchains/llvm/prebuilt/*/bin 2>/dev/null | head -1 || true)
api=26
for abi in "$@"; do
  if [ "$abi" = host ]; then
    cargo build --release
    mkdir -p "$out/host"
    cp target/release/libveyra_android.* "$out/host/"
    continue
  fi
  case $abi in
    arm64-v8a)   triple=aarch64-linux-android;    clang=aarch64-linux-android ;;
    armeabi-v7a) triple=armv7-linux-androideabi;  clang=armv7a-linux-androideabi ;;
    x86_64)      triple=x86_64-linux-android;     clang=x86_64-linux-android ;;
    *) echo "unknown ABI $abi" >&2; exit 1 ;;
  esac
  [ -n "$bin" ] || { echo "no Android NDK in $sdk/ndk" >&2; exit 1; }
  rustup target list --installed | grep -qx "$triple" || rustup target add "$triple"
  env_triple=${triple//-/_}
  export "CC_$env_triple=$bin/$clang$api-clang" "AR_$env_triple=$bin/llvm-ar"
  export "CARGO_TARGET_$(echo "$env_triple" | tr a-z A-Z)_LINKER=$bin/$clang$api-clang"
  # Newer Android TVs use 16 KB memory pages.
  export "CARGO_TARGET_$(echo "$env_triple" | tr a-z A-Z)_RUSTFLAGS=-C link-arg=-Wl,-z,max-page-size=16384"
  cargo build --release --target "$triple"
  mkdir -p "$out/$abi"
  cp "target/$triple/release/libveyra_android.so" "$out/$abi/"
done
