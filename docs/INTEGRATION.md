# Integration: Flutter UI ⇄ QEMU Ubuntu VM

## Reused from the original app (safe)
- Flutter terminal UX: xterm view, 8 themes (dark/light/solarized/
  neon/fairyfloss/panic/playdate), extra keyboard row
  (ESC/TAB/CTRL/ALT/arrows/PGUP/PGDN), drawer navigation, branding
  assets (`branding.png`, `logo.webp` copied from recovered assets).
- Rebuilt in `lib/main.dart` because the IPA contains only compiled
  Dart AOT — original source is not recoverable line-for-line.

## Removed (must not come back)
- Subscription/IAP paywall, ads, App Tracking Transparency, Firebase
  (Firestore/Messaging/Analytics), OpenAI chat + embedded `.env`
  credential, remote SSH/cloud-server accounts, `26Termux.dylib`
  (check0ver crack tweak), CydiaSubstrate/libsubstrate, GoogleService
  plist. Treat the original `.env` credential as compromised; rotate it.

## New backend
- QEMU aarch64-softmmu from UTM `ios-tci` sysroot:
  `--enable-tcg-threaded-interpreter` = TCG without JIT, no private
  entitlements, survives free-Apple-ID Sideloadly signing.
  (Full UTM `ios` build needs `dynamic-codesigning`/hypervisor
  entitlements that Sideloadly strips — do not use it.)
- Guest: Ubuntu 24.04 ARM64 cloud image, virt machine, 2 vCPU,
  1.5–2 GB RAM (free signing: no increased-memory entitlement),
  virtio disk (persistent, in app Documents), slirp user networking
  with host 2222 → guest 22, serial console ttyAMA0 bridged to xterm.
- `Ubuntu.utm` bundle (config.plist + disk image + seed.iso) ships in
  app Resources, copied to Documents on first launch. Keep the same
  bundle ID across 7-day re-signs or the disk is orphaned.

## Remaining native wiring (macOS build only)
`ios/Runner/QemuBridge.swift` defines the full channel contract
(start/stop/write/resize + serial EventChannel, first-launch copy).
`UbuntuVMController` must be implemented against the pinned
UTM/QEMUKit revision in CI (load `.utm` config, start QEMU in-thread
once per process, expose serial read/write). This cannot be compiled
or verified on Linux — no Xcode/Flutter/QEMU-iOS toolchain here.

## Security hardening before building
From `audit-utm.md`: upstream sysroot build downloads tarballs with
`curl -L`, no checksum verification, some over plain HTTP; several
bundled libs are EOL (OpenSSL 1.1.1b, libxml2 2.9.12, GStreamer
1.19.1). Before CI: pin SHA-256 for every tarball, HTTPS-only, trim
sysroot to headless serial-only (drop SPICE/GStreamer/GPU), SHA-pin
GitHub Actions, SPM `-onlyUsePackageVersionsFromResolvedFile`, grep
the checkout for network endpoints/telemetry, remove ATS arbitrary
loads + location/audio background modes + AltKit from Info.plist,
change bundle ID prefix to Ahmed's own.

## Docker
Not on iOS. Inside the Ubuntu guest Docker can run in principle
(real kernel), but TCG-interpreter speed + storage + no background
execution make it impractical; not preinstalled. `podman` rootless in
guest is the same story. For containers, use the guest's apt tools
directly.
