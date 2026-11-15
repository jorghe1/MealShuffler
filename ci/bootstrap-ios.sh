#!/usr/bin/env bash
set -euo pipefail

cd "${CM_BUILD_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"

if ! command -v xcodegen >/dev/null 2>&1; then
  if ! command -v brew >/dev/null 2>&1; then
    echo "XcodeGen mangler. Installer det med: brew install xcodegen" >&2
    exit 1
  fi
  brew install xcodegen
fi

plutil -lint MealShuffler/Info.plist
plutil -lint MealShuffler/PrivacyInfo.xcprivacy
plutil -lint MealShufflerWidget/PrivacyInfo.xcprivacy
plutil -lint MealShufflerShare/PrivacyInfo.xcprivacy
python3 ci/validate-localizations.py
python3 ci/check-localized-format.py
python3 ci/check-swift-structure.py
python3 ci/check-store-api.py
python3 ci/check-swift-call-labels.py
python3 ci/sync-theme-colors.py --check
xcodegen generate --spec project.yml
xcodebuild -project MealShuffler.xcodeproj -scheme MealShuffler -list
