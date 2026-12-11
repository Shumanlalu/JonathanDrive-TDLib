# JonathanDrive-TDLib

Public build mirror that compiles **official TDLib** for iOS from upstream source and
publishes a static XCFramework as a GitHub Release asset. It exists so the private
Jonathan Drive iOS app can link a real TDLib build without burning private-repo
macOS CI minutes.

This repository contains **no Jonathan Drive application code and no credentials**.

## What is built

- TDLib tag: `v1.8.71` (pinned; see `scripts/build-platform.sh`)
- OpenSSL: version pinned by TDLib's own `example/ios/Python-Apple-support.patch`,
  built through TDLib's official `example/ios/build-openssl.sh` inputs
  (BeeWare `Python-Apple-support` commit `6f43aba0...`)
- Slices:
  - `ios-arm64` (physical device)
  - `ios-arm64_x86_64-simulator` (universal simulator)
- Packaging: one merged static archive (`libtdjson.a`) per slice, containing TDLib
  and OpenSSL, packaged with `xcodebuild -create-xcframework`.
- Deployment target: iOS 16.0

Only two of the official example's ~16 platform variants are built; the rest are
irrelevant to iOS.

## Release asset

`tdjson.xcframework.zip` contains:

```
tdjson.xcframework/        static library XCFramework (device + simulator)
include/                   TDLib public JSON headers (td_json_client.h, td_log.h, ...)
BUILD_INFO.txt             exact pinned versions and Xcode build info
THIRD_PARTY_NOTICES.txt
```

The matching `.sha256` file is published alongside it.

## Licensing

TDLib is licensed under the Boost Software License 1.0. OpenSSL is licensed under the
Apache License 2.0. Both are open source; this repository only redistributes binaries
built unmodified from their official sources.

## Reproducing

Actions → **Build TDLib iOS XCFramework** → Run workflow. Each platform builds in
parallel on `macos-15-intel`; the package job creates and publishes the XCFramework.
