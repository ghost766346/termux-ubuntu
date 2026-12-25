# Termux Ubuntu (iPhone)

Termux-style Flutter terminal running a **real Ubuntu 24.04 ARM64 VM**
(QEMU full-system emulation, TCG threaded interpreter, no JIT) locally
on iPhone. No jailbreak, VPS, subscription, ads, or tracking.

- `lib/main.dart` — reconstructed original UI (themes, keyboard row,
  drawer), subscription/ads/tracking/Firebase/remote-backend removed
- `ios/Runner/QemuBridge.swift` — Flutter ⇄ QEMU serial bridge contract
- `.github/workflows/build-ipa.yml` — macOS CI: builds UTM `ios-tci`
  QEMU sysroot, Flutter app, packages unsigned IPA for Sideloadly
- `vm/` — Ubuntu guest seed + prepare script (pre-baked disk ships as
  a release asset, not in git)
- `docs/` — binary analysis, iOS research, UTM audit, VM boot test,
  integration notes

Guest login: `root` / `admin`, password `ubuntu` — change immediately.
Free-Apple-ID signing expires every 7 days; re-sign with the same
bundle ID to keep the persistent Ubuntu disk.
