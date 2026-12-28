# Termux Ubuntu (iPhone)

Termux-style Flutter terminal running a **real Ubuntu 24.04 ARM64 VM**
(QEMU full-system emulation, TCG threaded interpreter, no JIT) locally
on iPhone. No jailbreak, VPS, subscription, ads, or tracking.

- `lib/main.dart` — reconstructed original UI (themes, keyboard row,
  drawer), subscription/ads/tracking/Firebase/remote-backend removed
- `ios/Runner/QemuBridge.swift` — Flutter ⇄ QEMU serial bridge
- `ios/Runner/UbuntuVMController.swift` — dlopen'ed QEMU aarch64-softmmu
  (UTM ios-tci sysroot) + QEMUKit QMP + FIFO pipe serial console
- `ios/ci_patch.rb` — deterministic Xcode project patch applied in CI
  after `flutter create` (QEMUKit SPM, framework embed, resources)
- `.github/workflows/build-ipa.yml` — macOS CI: builds UTM `ios-tci`
  QEMU sysroot, Flutter app, packages unsigned IPA for Sideloadly
- `vm/` — Ubuntu guest seed + prepare script (pre-baked disk ships as
  a release asset, not in git)
- `docs/` — binary analysis, iOS research, UTM audit, VM boot test,
  integration notes

## v1.2 features
- File import/export phone <-> Ubuntu `~/Downloads` (SFTP via guest SSH
  on localhost:2222; Ubuntu must be booted and SSH up)
- Safari ports: guest 8080/8000/3000/5000 forwarded to iPhone localhost
  (open http://localhost:8080 in Safari while a server runs in Ubuntu)
- Shortcut command bar, copy terminal text/selection, OLED theme
- Cooling mode (1 vCPU, next boot), auto-login toggle
- Disk backup/restore via share sheet / file picker, and a stopped-VM
  disk-copy snapshot (one snapshot, inside app container)
- Sessions via tmux shortcut. No desktop/GUI. Shared folder (virtio-9p)
  not included: unproven in the iOS QEMU sysroot and a bad argv would
  break boot; import/export covers file transfer.

Guest login: `root` / `admin`, password `ubuntu` — change immediately.
Free-Apple-ID signing expires every 7 days; re-sign with the same
bundle ID to keep the persistent Ubuntu disk.
