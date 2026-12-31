#!/bin/bash
# What a fresh Mac on GitHub lacks for Tools/prepare.sh.
set -euo pipefail
# The Mac starts with Xcode 27.1, which can't sign Background Inference yet: the permission that lets
# the AI on the iPhone work while another app is open.
if [[ -d /Applications/Xcode_27.2.app ]]; then sudo xcode-select -s /Applications/Xcode_27.2.app; fi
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
