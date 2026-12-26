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

## Backend (implemented)
- QEMU aarch64-softmmu from UTM `ios-tci` sysroot (UTM 5.0.9,
  commit `3d4b8d8c`): `--enable-tcg-threaded-interpreter` = TCG
  without JIT, no private entitlements, survives free-Apple-ID
  Sideloadly signing. (Full UTM `ios` build needs
  `dynamic-codesigning`/hypervisor entitlements that Sideloadly
  strips — do not use it.)
- `ios/Runner/UbuntuVMController.swift`: dlopens
  `qemu-aarch64-softmmu.framework` from the app Frameworks dir,
  dlsyms `qemu_init`/`qemu_main_loop`/`qemu_cleanup`, runs QEMU on a
  dedicated pthread — the same in-thread launch UTM SE uses
  (adapted from UTM's Apache-2.0 UTMProcess/UTMQemuSystem).
  QEMUKit (SPM, pinned revision
  `0a62428bba7b246d36a4852cddc4d5c79d98fafb`, same as UTM's
  Package.resolved) provides QMP only; it has no launcher.
- Serial console (guest ttyAMA0, PL011) and QMP travel over FIFO
  pipes (`-chardev pipe,...`), the mechanism UTM uses for QMP in
  remote mode — not UTM's SPICE spiceport terminal, which would drag
  in CocoaSpice/GStreamer/display stack to move terminal bytes.
- Guest: Ubuntu 24.04 ARM64, `virt` machine, cortex-a72, 2 vCPU,
  1536 MB RAM (free signing: no increased-memory entitlement),
  UEFI pflash (edk2-aarch64-code.fd read-only from the bundled
  `qemu` resource folder = sysroot `share/qemu`;
  `Data/efi_vars.fd` seeded once from `edk2-arm-vars.fd`),
  virtio-blk qcow2 disk, slirp user networking host 2222 → guest
  22, virtio-rng + balloon, `-display none -vga none`.
  Login `root`/`admin`, password `ubuntu` — change it.
- Lifecycle: QEMU starts once per process (iOS constraint, same as
  UTM SE). Stop = QMP ACPI powerdown; relaunch the app to boot
  again. The UI says so instead of pretending to restart.
- `Ubuntu.utm` (`config.plist` in UTM 5.0.9 format,
  ConfigurationVersion 4, + `Data/ubuntu.qcow2`) ships in app
  Resources, copied to Documents on first launch (background
  queue). Keep the same bundle ID across 7-day re-signs or the
  disk is orphaned.

## CI wiring
Flutter scaffolding is generated in CI (`flutter create`), so
`ios/ci_patch.rb` (xcodeproj gem) deterministically patches the
generated project after the workflow stages:
`ios/Frameworks/*.framework` (sysroot `Frameworks/` — note: not
`lib/`; other `qemu-*-softmmu` targets pruned, aarch64 kept),
`ios/Runner/qemu/` (sysroot `share/qemu`), and
`ios/Runner/Ubuntu.utm/` (config.plist from `vm/Ubuntu.utm/` +
disk assembled from the release asset, SHA-256 verified).
The patch adds the Swift sources, registers QemuBridge in
AppDelegate, adds the QEMUKit SPM dependency, embeds+signs all
staged frameworks (QEMU embedded but not linked — it is dlopen'ed,
exactly as UTM does; only `glib-2.0.0.framework` is linked, for
QEMUKit's glib symbols), sets framework search/run paths,
deployment target 15.0 (sysroot SDKMINVER), and the folder
resources. The workflow then verifies the IPA actually contains
the QEMU framework, `qemu/` resources and `Ubuntu.utm` disk
before uploading the artifact.

Not compile-verified locally: this workspace is Linux (no
Xcode/Flutter). CI run #7 proved the sysroot builds and caches
(key `ios-tci-arm64-utm-3d4b8d8c-v2`, macos-26) and the Flutter UI
builds; the native wiring above is first exercised by the next CI
run with the updated workflow.

## Security hardening (still open)
From `audit-utm.md`: upstream sysroot build downloads tarballs with
`curl -L`, no checksum verification, some over plain HTTP; several
bundled libs are EOL (OpenSSL 1.1.1b, libxml2 2.9.12, GStreamer
1.19.1). Before redistributing: pin SHA-256 for every tarball,
HTTPS-only, SHA-pin GitHub Actions, grep the checkout for network
endpoints/telemetry. QEMU is GPL-2.0 (source offer required if
redistributing); UTM/QEMUKit frontend code is Apache-2.0.
Embedding all sysroot frameworks (rather than a pruned dyld
closure) is deliberate for now: dyld resolves
qemu-aarch64-softmmu's linked libraries at dlopen time regardless
of `-display none`; prune only with `otool -L` evidence from CI.

## Docker
Not on iOS. Inside the Ubuntu guest Docker can run in principle
(real kernel), but TCG-interpreter speed + storage + no background
execution make it impractical; not preinstalled. For containers,
use the guest's apt tools directly.
