#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../client"
if ! command -v flutter >/dev/null 2>&1; then
  echo 'Install the Flutter stable SDK and add flutter/bin to PATH first.' >&2
  exit 1
fi
# Generated host projects are checked in; regenerate only if a platform is missing.
if [[ ! -d android ]]; then
  flutter create --platforms=android --org cn.joybeat --project-name file_relay .
fi
python3 ../scripts/configure_platforms.py
flutter pub get
flutter analyze
