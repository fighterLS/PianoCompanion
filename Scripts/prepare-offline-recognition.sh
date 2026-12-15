#!/usr/bin/env bash
set -euo pipefail

if [[ $# -gt 1 || "${1:-}" == "--help" ]]; then
    printf 'Usage: bash Scripts/prepare-offline-recognition.sh [local-model-directory]\n'
    exit 0
fi

source_models="${1:-}"
root="$(cd "$(dirname "$0")/.." && pwd)"
build="$root/OfflineRecognition/Build"
models="$root/PianoCompanion/OfflineModels"
toolchain=1.98.0
mkdir -p "$build" "$models"

if ! command -v rustup >/dev/null; then
    printf 'Install Rust with rustup before preparing offline recognition.\n' >&2
    exit 1
fi
if ! rustup run "$toolchain" rustc --version >/dev/null 2>&1; then
    rustup toolchain install "$toolchain" --profile minimal --no-self-update
fi
targets="$(rustup target list --installed --toolchain "$toolchain")"
for target in aarch64-apple-ios aarch64-apple-ios-sim; do
    if ! printf '%s\n' "$targets" | grep -qx "$target"; then
        rustup target add --toolchain "$toolchain" "$target"
    fi
    sdk=iphoneos
    if [[ "$target" == *-sim ]]; then sdk=iphonesimulator; fi
    SDKROOT="$(xcrun --sdk "$sdk" --show-sdk-path)" IPHONEOS_DEPLOYMENT_TARGET=17.0 \
        CARGO_NET_GIT_FETCH_WITH_CLI=true \
        cargo +"$toolchain" build --manifest-path "$root/OfflineRecognition/Cargo.toml" \
            --target-dir "$build" --target "$target" --release --locked
done

checksum_matches() {
    [[ -f "$1" ]] && [[ "$(shasum -a 256 < "$1" | cut -d ' ' -f 1)" == "$2" ]]
}

stage="$(mktemp -d "$build/models.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT

prepare_model() {
    local short="$1" name="$2" checksum="$3"
    if checksum_matches "$models/$short.onnx" "$checksum"; then return; fi
    printf 'Preparing %s model\n' "$short"
    if [[ -n "$source_models" ]]; then
        cp "$source_models/$name.onnx" "$stage/$short.onnx"
    else
        curl --fail --location --show-error --retry 4 --retry-all-errors --continue-at - \
            --output "$build/$short.onnx.part" "https://partsong.app/models/$name.onnx"
        cp "$build/$short.onnx.part" "$stage/$short.onnx"
    fi
    if ! checksum_matches "$stage/$short.onnx" "$checksum"; then
        printf 'Model checksum failed for %s.\n' "$name" >&2
        exit 1
    fi
    mv "$stage/$short.onnx" "$models/$short.onnx"
    rm -f -- "$build/$short.onnx.part"
}

prepare_model segnet segnet_308-3296ccd40960f90ca6ab9c035cca945675d30a0f \
    6ed36640db4ef5d223098b6d5efe4eda97c66b24a2c72faab8a018c749003a8d
prepare_model encoder encoder_pytorch_model_509-2293bba14bfea47d9d28411339362af15fce4c31 \
    ee5767286c60dc3d567fe72b6560e7285261ede1535b4215153c199ab3057559
prepare_model decoder decoder_pytorch_model_509-2293bba14bfea47d9d28411339362af15fce4c31 \
    99a6ac39770616bc1a20d6c409bb85fbbe21ba47f972984f9ef834fb5741b96f

printf '%s\n' \
    'OTHER_LDFLAGS[sdk=iphoneos*][arch=arm64] = $(inherited) -force_load "$(SRCROOT)/OfflineRecognition/Build/aarch64-apple-ios/release/libpiano_offline_omr.a"' \
    'OTHER_LDFLAGS[sdk=iphonesimulator*][arch=arm64] = $(inherited) -force_load "$(SRCROOT)/OfflineRecognition/Build/aarch64-apple-ios-sim/release/libpiano_offline_omr.a"' \
    > "$stage/Link.xcconfig"
mv "$stage/Link.xcconfig" "$build/Link.xcconfig"
printf 'Offline recognition is ready. Build PianoCompanion in Xcode.\n'
