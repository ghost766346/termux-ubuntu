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

## Status 2026-12-26 (token pipeline)

- Ahmed connected a fine-grained GitHub token via Secure Vault (`custom.github-token`, bearer, api.github.com + uploads.github.com). Helper: `~/workspace/custom-connectors/custom.github-token/bin/github_token.py`.
- Verified: repo read 200 (public, push/admin), contents API writes, release creation, release asset uploads, Actions runs/jobs reads.
- `vm/Ubuntu.utm/config.plist` (commit 262854c) and `vm/ubuntu.qcow2.sha256` (commit 0e026aa) are on main. Runs #9 and #10 (old workflow) succeeded.
- Release `vm-disk-v1` (id 498516824) exists. The 1.43 GB disk could not upload as one asset (connection cut at ~423 s / ~1.05 GB twice), so it is uploaded as six 256 MB parts `ubuntu.qcow2.part-00`..`part-05` (sizes 268435456 x5 + 92667904 = 1434845184). The workflow reassembles the parts and SHA-256-verifies against `vm/ubuntu.qcow2.sha256`.
- BLOCKER: committing `.github/workflows/build-ipa.yml` with the token returned 403 "Resource not accessible by personal access token" — the token lacks the Workflows repository permission. Fix: Ahmed adds Workflows (read/write) to the token, or the signed-in cloud browser commits the workflow file (local copy at `repo/.github/workflows/build-ipa.yml`, also `~/workspace/your_files/termux-ubuntu/build-ipa.yml`, message "Wire QEMU VM into IPA build"). That commit triggers the first full QEMU+disk IPA build; sysroot cache key `ios-tci-arm64-utm-3d4b8d8c-v2` should hit.

## Status 2026-12-26 (runs #11-#13)

- Workflow committed via signed-in browser (commit 8e78bdc). Run #11 failed at "Patch Xcode project": Flutter 3.50.4's UIScene template registers plugins via `GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)` in `didInitializeImplicitFlutterEngine`, not `register(with: self)`. `ios/ci_patch.rb` now tries both anchors (plus a generic registry-expression fallback) and dumps AppDelegate.swift on failure (commit 3aed67b).
- Run #12: patch step succeeded (60 frameworks embedded), disk assembly SHA-verified; build failed on Swift errors — QEMULauncher/QEMUInterface/QEMUPort/QEMULogging live in the `QEMUKitInternal` module (now imported), plus `context!`, ambiguous `atexit_b`, `strdup` pointer types, and `Port.write` -> `writeData` fixes (commit 90b32bb).
- Run #13 was cancelled while queued (macos-26 capacity) before any step ran; the token also lacks Actions write (rerun API 403), so a docs push retriggers the build.

## Status 2026-12-26 (run #15 SUCCESS — full IPA built)

- Run #14 failed on one Swift error (`writeData` is `write(_:)` in Swift for QEMUPort); fixed in commit 0dc698d.
- **Run #15 succeeded end-to-end** (id 51998209235, head 0dc698d): sysroot cache hit, disk parts reassembled + SHA-verified, ci_patch OK (60 frameworks), unsigned iOS build success, IPA packaged, **Verify IPA contents success** (qemu-aarch64-softmmu.framework, glib, qemu/edk2 firmware, Ubuntu.utm/config.plist + Data/ubuntu.qcow2 1434845184 bytes all present).
- Artifact: `TermuxUbuntu-ipa`, id 17932052196, 1482593494 bytes (~1.48 GB), expires 2027-03-26. Download from the run page, unzip, Sideloadly-sign TermuxUbuntu.ipa with a free Apple ID (Developer Mode on, refresh every 7 days with the same bundle ID `com.ahmed.termuxUbuntu` so the Documents disk persists; 3 sideloaded apps max).
- First launch copies Ubuntu.utm (~1.4 GB) to Documents; boot is QEMU TCG-interpreter (slow, patient), serial console ttyAMA0, login `root`/`admin`, password `ubuntu` — **change it immediately** (`passwd`). QEMU starts once per process: after guest poweroff, force-quit + relaunch to boot again. Not yet device-tested; serial getty login is the main unproven piece (SSH was verified in the boot test, serial console was not).
- Repo left public per Ahmed's decision pending; revisit private after device test (private macOS minutes are limited).
