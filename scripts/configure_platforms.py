#!/usr/bin/env python3
"""Idempotently configure platform permissions after `flutter create`."""
from pathlib import Path

root = Path(__file__).resolve().parents[1] / 'client'
android = root / 'android/app/src/main/AndroidManifest.xml'
if android.exists():
    text = android.read_text()
    if 'android.permission.INTERNET' not in text:
        text = text.replace('<application', '<uses-permission android:name="android.permission.INTERNET"/>\n    <application', 1)
    if 'android:allowBackup=' not in text:
        text = text.replace('<application', '<application android:allowBackup="false"', 1)
    text = text.replace('android:label="file_relay"', 'android:label="FileRelay"')
    android.write_text(text)

for name in ['DebugProfile.entitlements', 'Release.entitlements']:
    path = root / 'macos/Runner' / name
    if path.exists():
        text = path.read_text()
        for key in ['com.apple.security.network.client', 'com.apple.security.files.user-selected.read-write']:
            if key not in text:
                text = text.replace('</dict>', f'\t<key>{key}</key>\n\t<true/>\n</dict>')
        path.write_text(text)

# Android 6+; the secure-storage plugin may itself select a higher SDK.
build = root / 'android/app/build.gradle.kts'
if build.exists():
    text = build.read_text().replace('minSdk = flutter.minSdkVersion', 'minSdk = maxOf(flutter.minSdkVersion, 23)')
    build.write_text(text)
print('Configured Android internet permission and macOS network and file entitlements.')
