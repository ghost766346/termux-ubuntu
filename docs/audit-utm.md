# UTM/QEMU source audit — for Flutter + Ubuntu 24.04 ARM64 iPhone app

Date: 2026-12-25. Auditor: subagent, plain-read inspection only.
Ahmed explicitly approved UTM/QEMU investigation/development. No repo build
scripts were run. Note: the runtime flagged the cloned tree as an
execution-risk source, so after one initial `git log/status/remote` read,
all further inspection was plain file viewing (no git, grep, or execution
inside the tree). A full line-by-line audit of every Swift file was
therefore not performed; findings below are from build scripts, CI,
project file, entitlements, config models, docs, and dependency lists.

## Identity

- Repo: https://github.com/utmapp/UTM.git
- Commit: `3d4b8d8cb1ce93a8b1a9610695c12487685f0c15`
  ("project: bumped version", 2026-11-18)
- Version: MARKETING_VERSION 5.0.9, build 132 (`Build.xcconfig`)
- License: Apache-2.0 (`LICENSE`). QEMU itself is GPL-2.0; SPICE and
  other sysroot libraries carry their own licenses (LGPL/GPL/BSD/MIT).
  Redistributing a derived IPA requires GPL compliance for QEMU
  (corresponding source offer) and Apache NOTICE attribution for UTM.
- No git submodules in this clone: no `.gitmodules` at root.
  `Documentation/iOSDevelopment.md` still says clone `--recursive`, and
  CI checks out `submodules: recursive`, but the actual dependency
  mechanism is (a) Swift Package Manager and (b) the sysroot build
  script downloading tarballs/clones. QEMU is **not** in the repo.

## QEMU origin and pinning

`patches/sources` is the single dependency manifest, sourced by
`scripts/build_dependencies.sh`:

- QEMU: `https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz`
  — UTM's QEMU fork, version-pinned by release tag, plus local patch
  `patches/qemu-10.0.12-utm.patch`.
- ~30 tarballs pinned by exact version in URL (glib 2.83.0, pixman
  0.38.0, spice-server 0.14.3, spice-gtk 0.42, libslirp v4.9.1 fork,
  zstd 1.5.2, libusb 1.0.25, gstreamer 1.19.1, etc.), each optionally
  patched from `patches/*.patch`.
- Git clones pinned by full commit SHA: WebKit/ANGLE
  `ed78ab6e…`, libepoxy, Vulkan-Loader, virglrenderer, mesa (GitLab
  fork), MoltenVK, dxmt, d3dmetal-native, Hypervisor (decompiled iOS
  Hypervisor.framework shim), libucontext. Good practice.
- **No checksum/signature verification anywhere**: `download()` does
  `curl -f -L -O "$URL"` and unpacks. A compromised mirror/CDN or
  re-tagged release would flow straight into the sysroot. Mitigation
  for our build: record SHA-256 of every tarball on first fetch and
  verify thereafter; prefer the prebuilt `Sysroot-*` CI artifacts only
  if we also pin/verify them.
- **Plain-HTTP sources**: libiconv and gettext from
  `http://ftp.gnu.org/...`, libxml2 from `http://xmlsoft.org/...`.
  MITM-able in transit (curl follows redirects, but initial request is
  cleartext). Must switch to HTTPS mirrors.
- **Old/EOL components** (CVE exposure, mostly guest/host attack
  surface via SPICE/image parsing): OpenSSL 1.1.1b (2019, EOL),
  libgcrypt 1.8.4, libxml2 2.9.12, GStreamer 1.19.1, libsoup 3.6.0,
  jpeg-turbo 1.5.3, pkg-config 0.29.2, LLVM 15.0.7 (host/D3D path).
  For a headless serial-only Ubuntu VM most of SPICE/GStreamer/GPU
  stack is unnecessary — trimming the sysroot (no SPICE client, no
  GStreamer, no Mesa/MoltenVK/DXMT, no USB) removes much of this.
- MoltenVK's `fetchDependencies` script pulls its own transitive deps
  at build time (not pinned in `patches/sources`).

## Swift Package Manager dependencies

`UTM.xcodeproj/project.pbxproj` declares remote SPM packages;
`Package.resolved` pins exact revisions for all 18 pins. Notable:
QEMUKit and CocoaSpice (utmapp, `branch: main` requirement — resolved
revision `0a62428b…` / `e239fab0…`, but a fresh resolve can drift),
SwiftTerm (osy fork, branch `fix/visionos-build`), AltKit (AltStore
JIT/refresh integration), ZIPFoundation, IQKeyboardManager,
InAppSettingsKit, swift-log, SwiftConnect, SwiftPortmap,
VisionKeyboardKit. Branch-based requirements are a reproducibility
risk: commit `Package.resolved` and build with
`-onlyUsePackageVersionsFromResolvedFile` / disable automatic updates.

## Build system

- `scripts/build_dependencies.sh -p <platform> -a arm64` builds the
  native sysroot (`sysroot-<platform>-arm64/`) on macOS: downloads,
  patches, cross-compiles with Xcode clang (iOS deployment target
  15.0), meson/cmake/autotools, converts dylibs to frameworks
  (`scripts/fixup.sh`, install_name_tool @rpath rewriting). Requires
  Homebrew (llvm, spirv-llvm-translator, libxcb, libxrandr, bison,
  meson, cmake, gettext, glib-utils, libgpg-error, nasm) + pip
  packages (six, pyparsing, pyyaml, setuptools, distlib, mako) +
  `xcpretty` gem. None of these host tools are version-pinned in CI
  (`brew install ...`, `pip3 install --break-system-packages`,
  `gem install`) — supply-chain and reproducibility weakness.
- Copies private IOKit/libkern headers from the macOS SDK into the
  sysroot and sed-patches them (needed for QEMU USB/IOKit on iOS).
  Private-API adjacent; fine for sideload, App Store risk.
- `scripts/build_utm.sh -k iphoneos -s iOS|iOS-SE|iOS-Remote -a arm64`
  runs `xcodebuild archive` with `CODE_SIGNING_ALLOWED=NO`, thins
  frameworks to arm64, ad-hoc signs frameworks.
- `scripts/package.sh <mode> <xcarchive> <out>`:
  - `ipa` / `ipa-hv` / `deb`: fake-signs with `ldid` embedding
    **private entitlements** (`dynamic-codesigning` = JIT,
    `com.apple.private.hypervisor`, `platform-application`,
    `no-sandbox`, IOKit user-client exceptions, increased memory).
    Only usable jailbroken/AppSync or as input to a re-signer that
    strips them. Sideloadly with a free Apple ID will strip/replace
    entitlements with the provisioning profile's — private ones do
    not survive, which is exactly why the SE/TCI variant exists.
  - `ipa-se`: fake-signs with only increased-memory +
    extended-virtual-addressing.
  - `ipa-signed` / `ipa-se-signed`: real signing via
    `xcodebuild -exportArchive` with team/profile (development
    signing; docs note `get-task-allow` is required for JIT builds).
- CI `.github/workflows/build.yml`: matrix builds sysroots
  (ios, ios-tci, simulators, macos, visionos…) and UTM schemes on
  macOS runners (self-hosted for utmapp org, else `macos-26`),
  caches sysroots keyed by hash of build scripts + patches + SHA
  (restore-keys fall back to older sysroots — a stale-cache risk to
  be aware of when forking), packages IPAs on release, uploads to
  App Store Connect for SE/Remote, dispatches AltStore/Cydia repo
  updates. Actions are tag-pinned (`actions/checkout@v3`,
  `cache@v4`, `upload-artifact@v4`, `apple-actions/import-codesign-certs@v1`,
  `peter-evans/repository-dispatch@v1`, `upload-release-asset@v1.0.2`)
  — not SHA-pinned. Release jobs use signing secrets
  (cert p12, App Store Connect key, provisioning profiles, PAT for
  dispatch, D3DMetal DMG URL secret). For our fork: use a minimal
  workflow (one sysroot `ios-tci-arm64`, one scheme), SHA-pin actions,
  no signing secrets in CI (unsigned IPA out, Sideloadly signs).

## TCG / JIT / SE variant — the decisive part

- `ios` platform: QEMU built with `--enable-shared-lib
  --enable-ucontext --with-coroutine=libucontext
  --enable-hvf-private`, normal TCG JIT. Requires
  `dynamic-codesigning` entitlement or debugger-attached launch
  (tethered/JIT-enabler) on stock iOS. Bundle `com.utmapp.UTM`.
- `ios-tci` platform (UTM SE): QEMU built with
  `--enable-tcg-threaded-interpreter` and a reduced target list
  (aarch64, i386, ppc, ppc64, riscv64, x86_64, m68k softmmu),
  USB build skipped. `WITH_QEMU_TCI` compile flag gates SE code.
  No JIT, no private entitlements → App Store / free-signing safe.
  Bundle `com.utmapp.UTM-SE`. This is the correct base for Ahmed:
  aarch64-softmmu included, TCG interpreter, no jailbreak.
  Performance is interpreter-class: headless Ubuntu usable for shell
  work, compiles will be slow.
- iOS runs QEMU **in-thread, once per process** (per repo docs):
  VM stop/start within one app launch is constrained; design the
  Flutter UX around one VM session per app launch (restart app to
  reboot VM cleanly if needed).
- Hypervisor.framework path (`--enable-hvf-private`, decompiled
  Hypervisor shim) is for M-series iPad; irrelevant on iPhone 14 Pro.

## Entitlements and bundle IDs

- `Platform/iOS/iOS.entitlements` (paid account): extended virtual
  addressing, increased memory limit, app group
  `group.$(PRODUCT_BUNDLE_PREFIX).UTM`. With
  `DEVELOPER_ACCOUNT_PAID=NO` (free account) iOS entitlements are
  empty — so free-signed builds get **no increased-memory
  entitlement**; guest RAM must stay conservative (~1.5–2 GB).
- Bundle IDs: `com.utmapp.UTM`, `com.utmapp.UTM-SE`,
  `com.utmapp.UTM-Remote`, helper extension
  `<id>.iOSHelper` (ExtensionKit, runs qemu-img out-of-process on
  iOS 26+; needs its own provisioning profile when signing manually —
  Sideloadly handles appex re-signing, but verify). Prefix is
  configurable via `CodeSigning.xcconfig`
  (`PRODUCT_BUNDLE_PREFIX`, `DEVELOPMENT_TEAM`) — we must change it
  to Ahmed's own prefix; do not ship `com.utmapp.*`.
- `Info.plist` flags to review/remove for our app:
  `NSAllowsArbitraryLoads=true` (ATS off), background modes
  `audio` + `location` (location used as keep-alive hack —
  `UTMLocationManager`, strings claim data never leaves device;
  remove for a clean app, accept suspension), microphone usage,
  Bonjour `_altserver._tcp` (AltKit), document type
  `com.utmapp.utm`, URL scheme `UTM`, file sharing enabled.
  `PrivacyInfo.xcprivacy` declares only UserDefaults/file-timestamp
  API use; no tracking domains declared.

## VM config, disk, serial console

- Config is Codable Swift trees serialized as plist inside a `.utm`
  package: `UTMQemuConfiguration` (+ System/QEMU/Display/Drive/
  Network/PortForward/Serial/Sharing/Sound/Input). Drives reference
  image files by name inside the bundle's data directory
  (`UTMQemuConfigurationDrive.imageName`, virtio default interface
  for `virt` machine, qcow2 or raw); external drives via bookmarks.
- Serial: `UTMQemuConfigurationSerial` modes include `builtin`
  (SwiftTerm terminal, default), TCP client/server, PTY. Built-in
  terminal is the natural Termux-style console: guest serial
  (ttyAMA0 on virt) → SwiftTerm view. For Flutter, either embed the
  native terminal view via platform view, or bridge serial bytes to
  Dart (xterm.dart) — byte bridge is cleaner for preserving the
  recovered Flutter UI/keyboard.
- Networking: user-mode slirp (libslirp fork) with port forwards
  (`UTMQemuConfigurationPortForward`) — forward host 2222 → guest 22
  for SSH; guest outbound NAT works, inbound LAN does not.
- QEMU argument generation: `UTMQemuConfiguration+Arguments.swift`
  + `QEMUArgumentBuilder`. EFI firmware (edk2) and pflash vars are
  part of the sysroot/VM bundle handling; vars file must be a
  writable copy per VM.

## Network endpoints / telemetry / update checks (observed)

Plain-read scope: no analytics SDKs in SPM list; privacy manifest
declares no tracking. Network-capable features found:
- VM download tasks (`UTMDownloadVMTask`, `UTMDownloadIPSWTask`,
  `UTMDownloadSupportToolsTask`, `UTMDownloadTask`) — user-initiated
  downloads of VM images/support tools.
- Remote feature (`Remote/`: UTMRemoteServer/Client, key manager) —
  UTM Remote app connects to a UTM server on another device; exclude
  from our build (use SE scheme, not iOS-Remote).
- Donation IAP (`UTMDonateStore`, `Donation.storekit`) — remove.
- AltKit — talks to AltServer on LAN for JIT/refresh; optional,
  remove if not using AltStore JIT.
- Release-notes view (`VMReleaseNotesView`) — likely fetches release
  info; verify/remove. No evidence of telemetry beacons in the files
  inspected, but a full grep audit was not possible under the
  plain-read restriction — do one on the Mac/CI checkout before
  building (search for URLSession endpoints, analytics, crash
  reporting).

## What must change to embed in the Flutter app with prebuilt Ubuntu

1. **Do not embed the UTM app; embed its engine.** Take the
   `ios-tci-arm64` sysroot frameworks (QEMU aarch64-softmmu as
   shared lib, glib, pixman, slirp, etc.) + QEMUKit/CocoaSpice
   (trimmed: no SPICE display needed if serial-only — but QEMUKit
   may pull CocoaSpice; evaluate a minimal QEMU C-API bridge instead)
   into the Flutter Runner target. Native Swift bridge plugin:
   start/stop VM, serial byte stream (EventChannel), resize,
   port-forward status, snapshot/reset.
2. **Trim the sysroot** for headless serial Ubuntu: drop SPICE
   client/server, GStreamer, Mesa/MoltenVK/ANGLE/DXMT/Vulkan, USB,
   sound, TPM. Keeps QEMU + glib + pixman + slirp + zstd. Smaller
   IPA, far less CVE surface, faster CI.
3. **Prebuilt VM bundle**: ship `Ubuntu.utm/` (config plist +
   `Data/ubuntu-24.04-arm64.qcow2` + EFI vars + cloud-init seed ISO)
   in app resources; on first launch copy to Documents (writable,
   persistent, survives re-signing if bundle ID stable). Disk must
   not live in the signed bundle (read-only). Grow qcow2 sparse;
   guest rootfs resize on first boot.
4. **Config**: machine `virt`, CPU `host`-equivalent max for TCI
   (use `cortex-a72`/`max` as TCI supports), 2–4 vCPU, 1536–2048 MiB
   RAM (free signing, no increased-memory entitlement), virtio-blk
   disk, virtio-net user/slirp with 2222→22 forward, serial builtin
   bridged to Flutter terminal, no display (or virtio-gpu disabled),
   RNG, RTC. Kernel boot via EFI + grub in image (cloud image) or
   direct kernel/initrd drives if using ubuntu-base.
5. **Flutter side**: preserve recovered UI/keyboard/navigation;
   replace SSH backend with the VM bridge; remove subscription, ads,
   Firebase, tracking, OpenAI key handling, and the injected dylib
   (already decided). Terminal bytes ⇄ serial; extra-key row sends
   control sequences to serial stdin.
6. **Signing**: own bundle prefix, SE/TCI entitlements only
   (none private), unsigned IPA from macOS CI → Sideloadly free
   Apple ID (7-day refresh, 3-app limit). Helper appex: either drop
   qemu-img helper (pre-size disk, no snapshots) to simplify signing,
   or keep and verify Sideloadly re-signs it.
7. **Supply-chain hardening for our fork**: SHA-256 pin every
   tarball, HTTPS-only sources, SHA-pin GitHub Actions, pin
   brew/pip host tools or use prebuilt sysroot artifact with
   recorded hash, commit Package.resolved + resolved-file-only
   builds, minimal CI permissions, no signing secrets in CI.
8. **Licensing**: keep Apache-2.0 notices for UTM-derived code,
   GPL-2.0 source offer for QEMU + patches, per-library licenses in
   app About screen; Ubuntu trademark care (call it "Ubuntu 24.04
   ARM64 VM", no Canonical endorsement claim).

## Verdict

UTM SE (ios-tci) is a sound, legitimate base: real QEMU
aarch64-softmmu, threaded TCG interpreter, no JIT/private
entitlements, serial terminal already present. Main risks are
supply-chain hygiene (no checksums, HTTP sources, unpinned host
tools/actions, branch SPM deps), EOL bundled libraries (mitigated by
trimming to headless), and iOS constraints (once-per-process QEMU,
memory ceiling without paid entitlement, 7-day free signing).
Nothing suspicious in the sense of hidden telemetry was found in the
inspected files; the private-entitlement fake-signing and
location-keep-alive are documented upstream behaviors to exclude
from Ahmed's build.
