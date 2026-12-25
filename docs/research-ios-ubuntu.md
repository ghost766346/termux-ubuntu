# Running Ubuntu 24.04 ARM64 locally on an iPhone 14 Pro (no jailbreak, $0, offline)

Research date: 2026-12-25. Target: iPhone 14 Pro (A16, 6 GB RAM), no jailbreak, no VPS, no subscriptions, $0 budget, persistent storage, APT support, maximum Ubuntu tool compatibility, offline operation.

## Executive summary

There are exactly two families of approaches that can work inside a non-jailbroken iOS app, and everything else (Docker, proot, chroot, native ELF execution) is blocked by the iOS security model:

1. **Full-system emulation** — boot a real Linux kernel inside a QEMU virtual machine (UTM / UTM SE). This gives genuine Ubuntu 24.04 ARM64 with a real kernel, real `apt`, systemd, namespaces/cgroups (so Docker *inside* the guest is at least theoretically possible), and maximum compatibility. The cost is performance: without JIT it is painfully slow; with a JIT enabler (StikDebug/AltJIT, which abuse the debugger entitlement on sideloaded apps) it becomes usable for a headless/server-style Ubuntu.
2. **User-mode emulation + syscall translation** — interpret guest instructions in-process and translate Linux syscalls to iOS/Darwin equivalents (iSH and its newer ARM64 forks). Much lighter and faster to start, persistent fake filesystem, package manager works for many packages, but no real kernel: no systemd, no Docker, incomplete syscall coverage, and glibc/Ubuntu userland compatibility is far less proven than Alpine/musl.

**Recommended architecture (maximum compatibility, $0):** a UTM-derived (or UTM itself) QEMU aarch64 full-system VM, headless Ubuntu 24.04 ARM64 server/cloud image on a persistent qcow2/raw disk in the app container, sideloaded with a free Apple ID via SideStore/AltStore (7-day refresh), JIT enabled per-launch via StikDebug where the iOS version supports it, with UTM SE's threaded interpreter as the no-JIT fallback. Pre-install packages into the disk image so it works fully offline; `apt` works offline only for already-cached/pre-installed packages (or with a local package cache/mirror baked in).

**Recommended architecture (best day-to-day usability, if Ubuntu purity is negotiable):** an iSH-ARM64-style user-mode interpreter with an aarch64 rootfs. But note upstream iSH is 32-bit x86 + Alpine; the ARM64 forks are young (2026) and Ubuntu/glibc support is unproven — treat as experimental.

There is no way to get Termux-style native execution on iOS. Android allows apps to `execve` native ELF binaries from their data directory (with restrictions) because Android is Linux; iOS is not Linux, forbids unsigned code execution, and has no Linux syscall layer at all.

---

## 1. The iOS constraints that decide everything

### 1.1 Sandbox and container
Every third-party app runs as user `mobile` inside its own sandbox container; it cannot see other apps' data or most of the filesystem, and anything beyond the container requires a signed entitlement or a user-granted, security-scoped bookmark. Persistent storage is therefore easy (Documents/Library in the container survives until the app is deleted), but there is no access to a real root filesystem, no `/proc`, no device nodes, no mounting.
Sources: https://folio.gurgul.pro/os/ios-sandbox-security-model.html , https://notes.ma7.dev/ios-internals-03-security-model/

### 1.2 Code signing: only Apple-approved code executes
Every executable page must trace back to a valid signature, enforced by AMFI (Apple Mobile File Integrity). Apps are signed by Apple (App Store) or by a developer certificate + provisioning profile. Downloaded/unsigned native code cannot be `exec`'d; libraries must share the app's Team ID (library validation). This alone kills "download an Ubuntu ELF binary and run it."
Sources: https://notes.ma7.dev/ios-internals-03-security-model/ , https://folio.gurgul.pro/os/ios-sandbox-security-model.html

### 1.3 W^X and no JIT for normal apps
iOS enforces W⊕X: a memory page cannot be simultaneously writable and executable. Generating machine code at runtime (JIT) requires the Apple-only `dynamic-codesigning` entitlement, held by Safari/WebKit's JavaScriptCore (and, in the EU/Japan, BrowserEngineKit content extensions). Normal apps — App Store or sideloaded — do not get it. App Review guideline 2.5.2 also forbids downloading code that changes app functionality.
Sources: https://saagarjha.com/blog/2020/02/23/jailed-just-in-time-compilation-on-ios/ , https://folio.gurgul.pro/os/ios-sandbox-security-model.html

The one practical loophole: a process being **debugged** is allowed invalid executable pages (breakpoints need to overwrite code), so a debugger attach sets `CS_DEBUGGED` and enables a limited JIT. Sideloaded apps signed with a development/personal certificate carry `get-task-allow`, so tools like AltJIT and StikDebug can attach a debugger (on-device via a loopback VPN + pairing file, iOS 17.4+ for StikDebug) and switch on JIT for that launch. It must be re-enabled every launch, depends on iOS version, and is not App Store legal.
Sources: https://saagarjha.com/blog/2020/02/23/jailed-just-in-time-compilation-on-ios/ , https://github.com/stikdebug/stikdebug/blob/HEAD/README.md , https://github.com/sidestore/sidestore-docs/blob/HEAD/docs/advanced/jit.mdx

### 1.4 No Linux kernel, no Linux syscalls, no fork/exec of foreign binaries
iOS runs the XNU/Darwin kernel. There are no Linux namespaces, cgroups, overlayfs, `ptrace` in the Linux sense, or Linux syscall numbers. Even a same-architecture (arm64) Ubuntu binary is an ELF linked against glibc expecting Linux syscalls — the kernel cannot load or service it. CPU architecture matching (A16 is arm64) does **not** make Ubuntu binaries runnable; the OS ABI is the blocker, not the ISA.

### 1.5 Background and memory limits
iOS suspends background apps aggressively and jetsam-kills apps that exceed memory limits; free Apple ID signing cannot grant `increased-memory-limit` / `extended-virtual-addressing` entitlements, which matters for QEMU guests with large RAM. The iPhone 14 Pro has 6 GB RAM total (A16), so a guest should be configured with ~1.5–2.5 GB RAM maximum, and long-running background services (sshd, daemons) will be frozen/killed when the app is backgrounded. "Persistent storage" is fine; "persistent running services" is not.
Sources: https://www.phonearena.com/phones/compare/Apple-iPhone-14-Pro/phones/s/11766 , https://udidsign.com/guides/utm-ios-qemu-windows-linux-vm-guide

---

## 2. Why the obvious approaches don't work

### Docker / Podman / containerd — impossible natively
Containers are not VMs: they are Linux processes isolated by Linux-kernel namespaces, cgroups, and overlay mounts, sharing the host Linux kernel. A container daemon must create namespaces (`unshare`/`clone`), write cgroups, and mount overlays — none of which exist on iOS, and there is no Linux kernel to share. Docker on an iPhone is therefore only possible *inside* a Linux VM guest (full-system emulation), where the guest kernel provides namespaces/cgroups — and even then it will be slow and storage-hungry.
Sources: https://Cosyra.com/guides/run-docker-on-termux.html , https://www.engineer-atlas.dev/os/learn/containers-and-the-os

### proot — impossible on iOS
PRoot is a user-space implementation of `chroot`/`mount --bind`/`binfmt_misc` that relies on Linux `ptrace` to intercept guest syscalls and rewrite paths, letting the **host Linux kernel** execute guest ELF binaries. On iOS there is no Linux `ptrace`, no ability to exec ELF binaries, and no Linux kernel underneath to service the translated syscalls. The entire mechanism presupposes a Linux host.
Source: https://raw.githubusercontent.com/proot-me/proot/master/doc/proot/manual.rst

### chroot — impossible
Real `chroot` needs privilege (`CAP_SYS_CHROOT` on Linux) and still only changes the root directory pointer for processes the host kernel executes. An iOS app has no such privilege and cannot exec guest binaries at all.

### Native ELF execution / "just compile Ubuntu tools for arm64" — impossible as Ubuntu
You can compile individual open-source tools as native iOS arm64 Mach-O binaries/frameworks bundled and signed inside the app (this is what a-Shell/LibTerm do). But that is not Ubuntu: no glibc, no ELF, no `apt`, no arbitrary package installation, and every binary must be pre-built, bundled, and signed. Downloaded native code can never be executed.

### QEMU user-mode (linux-user) — not directly usable
QEMU's linux-user mode runs a single Linux binary by translating its syscalls to the **host Linux kernel**. It assumes a Linux host; on iOS the syscall translation layer would have to be rewritten against Darwin/iOS APIs — at which point you have reinvented iSH. Stock `qemu-aarch64` cannot be dropped into an iOS app to run Ubuntu binaries.
Sources: https://qemu-67aa4a.gitlab.io/about/emulation.html , https://deepwiki.com/revng/qemu-upstream/9.1-linux-user-internals

---

## 3. Option A: Full-system emulation — QEMU / UTM / UTM SE

UTM is a QEMU-based full-system emulator/VM host for iOS/macOS. It emulates the whole machine (MMU, devices), so a real Linux kernel boots and Ubuntu behaves like Ubuntu: real `apt`, systemd, kernel modules (within the guest), namespaces/cgroups, persistent virtual disk. Frontend is Apache-2.0, but it bundles (L)GPL components (QEMU itself is GPL; gstreamer plugins statically linked) — relevant if redistributing a fork.
Source: https://raw.githubusercontent.com/utmapp/UTM/HEAD/README.md

### The JIT problem and UTM SE
QEMU's TCG normally JIT-compiles guest code to host code. On iOS that needs a jailbreak or a JIT workaround. **UTM SE** ("Slow Edition", the App Store build) replaces JIT with a threaded interpreter (TCTI), similar in spirit to iSH's gadget interpreter. It needs no jailbreak or workarounds, supports ARM/PPC/RISC-V/x86 (32+64-bit), and is free on the App Store — but it is *very* slow: modern Linux desktops are impractical, installs can take hours, and even terminal logins can crawl on older hardware. A headless minimal Ubuntu ARM64 is the only sane guest, and even that will feel like a very old, slow machine. Battery drain and heat are significant.
Sources: https://raw.githubusercontent.com/utmapp/UTM/HEAD/README.md , https://www.omgubuntu.co.uk/2024/07/utm-se-qemu-pc-emulator-apple-app-store , https://apps.apple.com/us/app/utm-se-retro-pc-emulator/id1564628856 , https://www.cloudspress.com/iphone-pc-emulator-utm-se-is-approved-what-it-can-actually-do/

### Full UTM sideloaded + JIT enabler (the usable path)
The full `UTM.ipa` sideloaded via AltStore/SideStore can use QEMU TCG JIT **if** JIT is enabled for that launch via a debugger-attach tool: AltJIT (computer-assisted) or StikDebug (on-device, iOS 17.4–18.x fully supported; iOS 26+ supported with limited app availability; needs a pairing file + loopback VPN, re-enable after every force-close/restart). UTM's own docs recommend AltStore (auto-refresh signing every 7 days) or SideStore (refresh on-device), and note JIT may require a separate enabler such as StikDebug. Hypervisor acceleration is **not** available on iPhone (M1 iPad or newer only), so even "JIT UTM" is emulation, not virtualization — but TCG JIT on an A16 running an aarch64 guest is orders of magnitude faster than the interpreter and is the only route to a genuinely usable Ubuntu.
Sources: https://github.com/utmapp/docs.getutm.app/blob/HEAD/installation/ios.md , https://github.com/stikdebug/stikdebug/blob/HEAD/README.md , https://github.com/sidestore/sidestore-docs/blob/HEAD/docs/advanced/jit.mdx

### Practical guest configuration for iPhone 14 Pro
- Guest: Ubuntu 24.04 ARM64 **server/cloud image** (or ubuntu-base rootfs installed into an ext4 image with a generic arm64 kernel + initrd), headless, serial console or SSH-to-localhost style access via QEMU user networking port-forward.
- RAM: 1.5–2.5 GB (6 GB device, jetsam limits, no increased-memory entitlement on free signing). vCPUs: 2–4 (emulated; more threads ≠ linear speedup, and heat).
- Disk: persistent qcow2/raw image (8–32 GB sparse) in app Documents; survives app updates/re-signing as long as the app container isn't deleted. **Warning:** if the sideloaded app expires and is deleted/reinstalled with a different bundle ID, the container (and disk) can be lost — keep the same bundle ID and refresh before expiry, and export backups via Files.
- Offline: pre-install all needed packages into the image before going offline; keep `/var/cache/apt/archives` populated or bake a local `.deb` cache/mirror into the image so `apt install` works offline for cached packages. Plain `apt update` inherently needs network.
- Expect: boot in tens of seconds to a few minutes with JIT; minutes-to-impractical without JIT. No GPU acceleration for the guest desktop; skip GNOME entirely.

### Licensing for building your own UTM-derived app
UTM frontend: Apache-2.0. QEMU: GPL-2.0 (with components under LGPL). Redistributing a combined IPA triggers GPL obligations (source offer etc.). For personal sideloading this is mostly a non-issue; for public distribution it must be handled. Building UTM from source requires a Mac/Xcode (or a macOS CI runner).
Source: https://raw.githubusercontent.com/utmapp/UTM/HEAD/README.md

---

## 4. Option B: User-mode emulation + syscall translation — iSH and ARM64 forks

### Upstream iSH
iSH runs a Linux shell on iOS using **user-mode 32-bit x86 (i386) emulation** and syscall translation, with an Alpine Linux rootfs (musl, `apk`, not `apt`). Its interpreter ("Asbestos") uses threaded-code gadgets — precompiled host code fragments dispatched in sequence — so it needs no JIT and is App Store legal. Filesystem is a persistent "fakefs" in the app container, exposed to Files. Limitations: 32-bit x86 only (no arm64 Ubuntu packages), Alpine not Ubuntu, incomplete syscall coverage (not every package works), no systemd/Docker/kernel features, and emulation speed well below native. License: GPL-3.0 with an App Store distribution exception (`LICENSE.IOS`).
Sources: https://github.com/ish-app/ish/ , https://www.trmn.sh/terminals/ish

### ARM64 forks (2026, experimental)
Newer forks (e.g. `ish-arm64` derivatives such as ios-linuxkit / OpenMinis' fork) add an AArch64 guest backend to the Asbestos interpreter: aarch64 Alpine rootfs, 48-bit guest address space, Linux syscall layer, signals, sockets, fakefs, claiming same-architecture gadget dispatch several times faster than the x86 backend for compute. This is the closest thing to "Termux-like" on iOS and the only user-mode route that could even attempt an Ubuntu arm64 rootfs. Caveats: young forks, Alpine/musl is the tested rootfs, Ubuntu's glibc + `apt`/`dpkg` maintainer scripts + systemd assumptions will hit unimplemented syscalls and missing `/proc`/`/sys` semantics; expect a long tail of breakage. No Docker, no kernel, no systemd — ever — in this model.
Sources: https://github.com/rcarmo/ios-linuxkit , https://github.com/openminis/openminis/blob/HEAD/docs/specs/ios-sandbox-ish-summary.md

### Verdict for Option B
Best startup time, best battery, truly offline, persistent, $0, App Store-safe in principle. But it cannot deliver "maximum Ubuntu tool compatibility" today: upstream is x86/Alpine, and ARM64/Ubuntu support is experimental. It is a research project, not a dependable Ubuntu.

---

## 5. Option C: Native Unix-like terminals — a-Shell, LibTerm, Blink

These do not run Linux at all; they bundle tools compiled natively for iOS arm64 (Mach-O) and run them in-process/in-sandbox via frameworks like `ios_system`. Fast and offline, but no Ubuntu, no `apt`, no arbitrary binaries.

- **a-Shell**: free, App Store, BSD-3. Bundles a large command set (python3, lua, perl, JS, clang→WebAssembly, TeX, vim, git via lg2, ssh/scp/curl). Commands are native arm64; C programs compile to WASM and run interpreted (no sockets/forks in WASM). `pip` works only for pure-Python packages. Sandbox home is `~/Documents`; folder access via bookmarks. Excellent as a local Unix toolbox; not Ubuntu.
  Sources: https://github.com/holzschu/a-shell , https://apps.apple.com/sg/app/a-shell/id1473805438
- **LibTerm**: free, MIT, sandboxed terminal with Python 2.7/3.7, Lua 5.3, clang→LLVM IR interpreted by `lli`, ~80 commands, a `package` command for third-party (script) commands. Largely unmaintained (App Store build from 2020). Not Ubuntu.
  Sources: https://raw.githubusercontent.com/ColdGrub1384/LibTerm/master/README.md , https://opensource.com/article/20/9/run-linux-ios
- **Blink Shell**: excellent SSH/Mosh client with a small local shell (vim, curl, etc.), GPL-3.0 source, but the app is a **subscription** ($19.99/year after trial; Blink Build cloud machines extra) and its Linux is on a remote server — violates $0/no-subscription/no-VPS/offline. Ruled out.
  Sources: https://termdex.dev/tools/blink-shell , https://serverchime.app/compare/serverchime-vs-blink-shell

---

## 6. Ubuntu 24.04 ARM64 rootfs availability and size

- **ubuntu-base**: Canonical publishes minimal rootfs tarballs per release/architecture at cdimage.ubuntu.com. `ubuntu-base-24.04.x-base-arm64.tar.gz` is ~28.5 MiB compressed (~80–100 MB extracted), containing bash, coreutils, apt/dpkg and little else — ideal seed for a VM disk image or an experimental user-mode rootfs. Point releases (24.04.3/24.04.4/24.04.5…) are published with SHA256SUMS.
  Sources: https://mirror.leaseweb.com/ubuntu-cdimage/ubuntu-base/releases/24.04/release/ , https://dangvitin.github.io/linuxlearn/part5-rootfs/ch35A-ubuntu-base.html
- **Ubuntu Server / cloud images (arm64)**: preinstalled server images and cloud images exist for arm64 and are the practical choice for a QEMU guest (kernel + initrd + cloud-init or preconfigured user). Larger (hundreds of MB compressed, several GB installed) but far less manual setup than ubuntu-base. For offline use, either image must be customized **before** going offline (install packages, create user, disable cloud-init network waits, populate apt cache).
- Note: ubuntu-base has no kernel. In a VM you must supply a kernel/initrd (from the server image or `linux-image-generic` arm64 packages) and boot via QEMU `-kernel/-initrd` or UEFI (AAVMF) + bootloader. In user-mode emulation there is no kernel at all — the interpreter *is* the kernel substitute.

---

## 7. Building and signing an IPA without a Mac ($0)

### The toolchain reality
Compiling an iOS app requires Xcode, which runs only on macOS. Without owning a Mac, the $0 route is a **macOS CI runner** (e.g. GitHub Actions `macos-latest`, free/unlimited for public repos; private-repo macOS minutes are billed at 10×) building an **unsigned** IPA (`CODE_SIGNING_ALLOWED=NO`), then signing/installing on-device with a free Apple ID via AltStore/SideStore/Sideloadly. Cross-platform frameworks (Flutter, React Native/Expo) follow the same rule: the iOS compile step still happens on macOS somewhere.
Sources: https://pawanjoshi.dev/blog/ios-apps-on-windows-github-actions , https://github.com/adro0303/ipa-builder/blob/HEAD/README.md , https://dev.to/mattbusel/build-an-ios-app-on-windows-how-21-apps-shipped-with-no-mac-3j15

### Free Apple ID (Personal Team) limits
- Signature/provisioning expires after **7 days**; the app then won't launch until refreshed (data/container remain if you refresh rather than delete/reinstall).
- Max **3 sideloaded apps** per device at once (AltStore/SideStore themselves consume one slot), 10 App IDs per 7 days (extensions consume App IDs too — keep the app extension-free), 3 devices.
- No paid-program entitlements: no increased memory limit, no push/App Store/TestFlight distribution, limited capabilities. Developer Mode must be enabled (iOS 16+).
- Paid Apple Developer Program ($99/year) removes the 7-day/3-app limits — excluded by the $0 requirement.
Sources: https://esignios.app/blog/free-apple-id-vs-developer-account , https://tms-outsource.com/blog/posts/how-to-sideload-apps-on-iphone/ , https://esignios.app/blog/esign-vs-altstore-vs-sidestore-vs-sideloadly

### AltStore vs SideStore vs Sideloadly
- **AltStore Classic**: needs AltServer on a Mac/Windows PC on the same Wi-Fi to install and refresh; can auto-refresh in background when the computer is available. UTM officially recommends it (has an AltStore source with updates).
- **SideStore**: fork that refreshes **on-device** via a loopback VPN (LocalDevVPN) after one-time computer pairing — best for "no computer nearby" weekly refresh; pairing file can expire after iOS updates/resets. Also recommended by UTM docs; same AltStore source works.
- **Sideloadly**: desktop (Mac/Windows) one-off installer with optional background re-sign daemon; simplest for single installs.
All three sign with your own free Apple ID; none is a jailbreak. Budget two of your three free slots: SideStore/AltStore + the Ubuntu app (StikDebug for JIT would be a third — plan slots carefully; StikDebug can also be the thing you swap in/out, or use AltJIT from the computer instead).
Sources: https://github.com/utmapp/docs.getutm.app/blob/HEAD/installation/ios.md , https://esignios.app/blog/esign-vs-altstore-vs-sidestore-vs-sideloadly , https://github.com/toemeler/orca-ios-ipa/blob/HEAD/docs/SIDELOADING.md

### App Store route
UTM SE (interpreter-only) is already on the App Store for free, which is the zero-maintenance option — at interpreter speed. A new custom app with JIT, or one whose purpose is running a general-purpose OS, should not be assumed App Store-approvable; sideloading is the realistic distribution for a custom build.

---

## 8. Comparison against the requirements

| Requirement | UTM SE (App Store) | Full UTM sideloaded + JIT | iSH (upstream) | iSH-ARM64 fork + Ubuntu rootfs | a-Shell |
|---|---|---|---|---|---|
| No jailbreak | ✅ | ✅ (JIT enabler, version-dependent) | ✅ | ✅ | ✅ |
| $0 / no subscription | ✅ free | ✅ free (free Apple ID) | ✅ free | ✅ (build it yourself) | ✅ free |
| Real Ubuntu 24.04 ARM64 | ✅ guest | ✅ guest | ❌ Alpine i386 | ⚠️ experimental, glibc/apt breakage likely | ❌ |
| APT support | ✅ (in guest) | ✅ (in guest) | ❌ apk | ⚠️ maybe, partial | ❌ |
| Max tool compatibility | ✅ real kernel | ✅ real kernel | ⚠️ syscall gaps | ⚠️ syscall gaps | ❌ fixed command set |
| Persistent storage | ✅ disk image | ✅ disk image | ✅ fakefs | ✅ fakefs | ✅ Documents |
| Offline | ✅ if image pre-built | ✅ if image pre-built | ✅ | ✅ | ✅ |
| Performance | ❌ very slow | ⚠️ usable headless | ⚠️ slow-ish, fast start | ⚠️ better, unproven | ✅ native |
| Maintenance | ✅ none | ❌ 7-day refresh + JIT per launch | ✅ none | ❌ 7-day refresh | ✅ none |
| Docker | ⚠️ in guest, very slow | ⚠️ in guest, slow | ❌ | ❌ | ❌ |

---

## 9. Recommended architecture

**For "actual Ubuntu 24.04 ARM64, maximum compatibility, $0":**

1. **Engine**: QEMU aarch64 full-system emulation via UTM (use UTM itself, or a UTM-derived build if a custom IPA is required — respect Apache-2.0 frontend + GPL QEMU obligations). TCG JIT when available; threaded-interpreter (SE) fallback.
2. **Guest image**: pre-built headless Ubuntu 24.04 ARM64 (server/cloud image customized offline-in-advance): user created, SSH/console ready, needed packages pre-installed, apt cache populated for offline installs, cloud-init network waits disabled, serial console enabled. Persistent qcow2/raw disk (sparse, e.g. 16–32 GB virtual) in the app container; exportable backup via Files.
3. **VM sizing (iPhone 14 Pro, 6 GB RAM)**: 2–4 vCPUs, 1.5–2.5 GB RAM, user-mode networking with localhost port-forward for SSH, no desktop/GPU.
4. **Distribution/signing**: unsigned IPA built on a macOS CI runner (GitHub Actions, public repo = $0), sideloaded with free Apple ID via **SideStore** (on-device 7-day refresh, no PC needed after pairing), same bundle ID forever to preserve the container/disk. Developer Mode on.
5. **JIT**: StikDebug (iOS 17.4–18.x; check iOS 26+ support status for the exact version) or AltJIT from a computer; re-enable each launch. Without JIT, fall back to interpreter mode and set expectations accordingly (or use App Store UTM SE and skip sideloading entirely).
6. **Honest limits to communicate**: emulation not virtualization (no hypervisor on iPhone); background execution will be suspended/killed (no always-on daemons); weekly re-signing; 3-app free limit; battery/heat; Docker only inside the guest and slow; `apt update`/new packages need network unless cached.

**If usability beats Ubuntu purity:** ship an iSH-ARM64-style user-mode app with an aarch64 rootfs and treat Ubuntu/glibc support as a compatibility project (syscall coverage work), accepting no systemd/Docker/kernel. Do not promise full Ubuntu compatibility from this route today.

**Explicitly not feasible:** Docker/proot/chroot/native ELF execution on iOS; Termux-style package installation of arbitrary native binaries; App Store distribution of a JIT-enabled build; permanent installation with a free Apple ID; background Linux services.

---

## Sources

- iOS security model / sandbox / W^X: https://folio.gurgul.pro/os/ios-sandbox-security-model.html ; https://notes.ma7.dev/ios-internals-03-security-model/
- Jailed JIT / CS_DEBUGGED: https://saagarjha.com/blog/2020/02/23/jailed-just-in-time-compilation-on-ios/
- StikDebug: https://github.com/stikdebug/stikdebug/blob/HEAD/README.md ; SideStore JIT docs: https://github.com/sidestore/sidestore-docs/blob/HEAD/docs/advanced/jit.mdx
- UTM README (SE, licensing): https://raw.githubusercontent.com/utmapp/UTM/HEAD/README.md
- UTM iOS install docs: https://github.com/utmapp/docs.getutm.app/blob/HEAD/installation/ios.md
- UTM SE performance/App Store: https://www.omgubuntu.co.uk/2024/07/utm-se-qemu-pc-emulator-apple-app-store ; https://apps.apple.com/us/app/utm-se-retro-pc-emulator/id1564628856 ; https://www.cloudspress.com/iphone-pc-emulator-utm-se-is-approved-what-it-can-actually-do/
- iSH: https://github.com/ish-app/ish/ ; https://www.trmn.sh/terminals/ish
- iSH ARM64 forks: https://github.com/rcarmo/ios-linuxkit ; https://github.com/openminis/openminis/blob/HEAD/docs/specs/ios-sandbox-ish-summary.md
- a-Shell: https://github.com/holzschu/a-shell ; https://apps.apple.com/sg/app/a-shell/id1473805438
- LibTerm: https://raw.githubusercontent.com/ColdGrub1384/LibTerm/master/README.md ; https://opensource.com/article/20/9/run-linux-ios
- Blink: https://termdex.dev/tools/blink-shell ; https://serverchime.app/compare/serverchime-vs-blink-shell
- Docker/containers: https://Cosyra.com/guides/run-docker-on-termux.html ; https://www.engineer-atlas.dev/os/learn/containers-and-the-os
- PRoot: https://raw.githubusercontent.com/proot-me/proot/master/doc/proot/manual.rst
- QEMU user-mode: https://qemu-67aa4a.gitlab.io/about/emulation.html
- Ubuntu base rootfs: https://mirror.leaseweb.com/ubuntu-cdimage/ubuntu-base/releases/24.04/release/ ; https://dangvitin.github.io/linuxlearn/part5-rootfs/ch35A-ubuntu-base.html
- Free Apple ID / sideloading: https://esignios.app/blog/free-apple-id-vs-developer-account ; https://esignios.app/blog/esign-vs-altstore-vs-sidestore-vs-sideloadly ; https://tms-outsource.com/blog/posts/how-to-sideload-apps-on-iphone/ ; https://github.com/toemeler/orca-ios-ipa/blob/HEAD/docs/SIDELOADING.md
- Building IPA without a Mac: https://pawanjoshi.dev/blog/ios-apps-on-windows-github-actions ; https://github.com/adro0303/ipa-builder/blob/HEAD/README.md ; https://dev.to/mattbusel/build-an-ios-app-on-windows-how-21-apps-shipped-with-no-mac-3j15
- iPhone 14 Pro specs (A16, 6 GB RAM): https://www.phonearena.com/phones/compare/Apple-iPhone-14-Pro/phones/s/11766
