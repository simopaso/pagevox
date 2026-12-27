#!/bin/bash
# Selects the newest Xcode on the runner, not the image's default: the SDK an app is
# built with decides its layout on iPhone Duo. With the iOS 26 SDK it runs
# letterboxed in compatibility mode; only the iOS 27.1 SDK or later fills both
# displays, and no Info.plist key changes it. So an older SDK is an error.
set -euo pipefail
newest=$(ls -d /Applications/Xcode_*.app | grep -E 'Xcode_[0-9.]+\.app$' | sort -V | tail -1)
sudo xcode-select -s "$newest"
xcodebuild -version
sdk=$(xcrun --sdk iphoneos --show-sdk-version)
echo "iOS SDK $sdk"
if [ "$(printf '%s\n' 27.1 "$sdk" | sort -V | head -1)" != "27.1" ]; then
  echo "::error::iOS SDK $sdk is older than 27.1: the app would run letterboxed on iPhone Duo"
  exit 1
fi
echo "version=$(xcodebuild -version | tr '\n' ' ' | tr -cd 'A-Za-z0-9.')" >> "$GITHUB_OUTPUT"
