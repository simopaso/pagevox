#!/bin/bash
# Everything the Xcode project needs that isn't in git: the shared framework from the
# "shared" job, the interface's words from the Android app's translations, and the
# project itself. Run from the repository root on the build machine.
set -euo pipefail
mkdir -p ios/shared/build/XCFrameworks/release
tar -xzf "$RUNNER_TEMP/core.tgz" -C ios/shared/build/XCFrameworks/release
python3 ios/tools/android_strings.py
command -v xcodegen > /dev/null || HOMEBREW_NO_AUTO_UPDATE=1 brew install xcodegen
cd ios && xcodegen generate
