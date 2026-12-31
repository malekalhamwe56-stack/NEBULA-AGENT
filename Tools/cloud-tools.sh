#!/bin/bash
# What a fresh Mac on GitHub lacks for Tools/prepare.sh.
set -euo pipefail
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
xcrun metal --version >/dev/null 2>&1 || xcodebuild -downloadComponent MetalToolchain
command -v xcodegen >/dev/null || HOMEBREW_NO_AUTO_UPDATE=1 brew install -q xcodegen
if ! command -v rustup >/dev/null; then
    curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain none
    echo "$HOME/.cargo/bin" >>"$GITHUB_PATH"
    export PATH="$HOME/.cargo/bin:$PATH"
fi
rustup toolchain install 1.95.0 --profile minimal
rustup target add --toolchain 1.95.0 aarch64-apple-ios
