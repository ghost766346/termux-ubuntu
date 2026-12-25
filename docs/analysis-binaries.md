# Reference bundle analysis — binaries & Flutter assets

Scope: read-only static inspection of `reference/` (no binary executed, no secrets reproduced).
Tools: `file`, `strings`, a small Python Mach-O load-command parser, `plistlib`, gzip decompression of `NOTICES.Z`. GNU `nm`/`objdump` on this host don't support Mach-O, so symbols were taken from `strings` and the Mach-O symbol-table header counts.

## 1. What this app actually is (verdict)

**It is not a local Linux/Ubuntu runner. It is a remote SSH/SFTP terminal client + "cloud Linux terminal" + OpenAI chat app, sold by subscription, and this copy is a cracked IPA.**

Evidence, strongest first:

1. **Bundle ID is `com.fau.sshterminal`**; Dart package name is `prompt_3` (148 `package:prompt_3/...` strings). Display name "Termux", internal name `prompt_3`.
2. **SSH is the core**: `dartssh2` package (52 references), 295 `ssh` strings, 91 `sftp` strings in the Dart AOT binary. App source files recovered from strings include `core/services/server_service.dart`, `check_servers_service.dart`, `ssh_key_service.dart`, `subuser_service.dart`, `models/server_model.dart`, `sub_user_model.dart`, widgets `add_new_server.dart`, `quick_connect_modal.dart`, `sftp_app_bar.dart`, `upload_file.dart`, and views `Terminal/`, `Linux Terminal/` (with `sftp_body.dart`).
3. **Marketing strings say "cloud"**: `Fully functional Cloud Linux Terminal`, `Powerful Linux Terminal Emulation`, `Connecting to Linux Terminal...`, `Seamless Server Connectivity`, `One-Click Connections to Saved Servers`. The single `Ubuntu` string and 25 `linux` strings are UI/copy, not a rootfs.
4. **Server allocation model**: `SubUserService`, `getSubUserByIndex`, `No subUsers or IPs found.` — the backend (Firebase/Firestore, project `prompt3-7c00a`) appears to hand out sub-user accounts/IPs on the developer's servers for the "Linux Terminal" feature. `CheckServersService` + "We will frequently check and send notifications to your email if your servers cannot be reached" = monitoring of remote hosts.
5. **AI chat**: `dart_openai` package, `https://api.openai.com`, `/chat/completions`, model string `gpt-4o-mini`, `views/chat_bot/chat_assistant.dart`, `gpt_markdown` + `flutter_math_fork` for rendering answers, and `flutter_dotenv` reading `OPENAI_API_KEY` from a bundled `.env` (the credential the recovery README says was omitted — it must be treated as compromised and never reused).
6. **Subscription paywall**: `in_app_purchase` + StoreKit, `views/Subscription/subscription_screen.dart` (+ onboarding/Android variants), "Upgrade to Termux Pro", "3-day Free Trial", "This feature is only available in pro version!". Privacy/terms at `freeaiutils.com/termux/...`.
7. **No local-Linux machinery anywhere**: zero strings for `proot`, `qemu`, `debian`, `apt-get`, `dpkg`, `rootfs`, `busybox`, `alpine`, `docker` in any of the three binaries; no rootfs/tarball/kernel assets in `flutter_assets` (2,189 files, ~21 MB, all images/fonts/icons); `NativeAssetsManifest.json` is empty (`"native-assets":{}`); no linked library that could emulate or translate Linux binaries (see §3). The only "local execution" component is `flutter_pty` (a PTY plugin, 2 references) — on iOS that can only spawn processes inside the app sandbox, and there is no bundled shell/userland for it to spawn; it is most plausibly vestigial or used for a trivial local shell stub. It does not provide Ubuntu/APT.
8. **Terminal rendering is a vendored xterm fork**: `core/utils/xterm_custom_lib/...` (~60 files) plus the `xterm` package in NOTICES — a VT100/xterm emulator UI feeding SSH channels (`SSHPtyConfig`, `SSH_Message_Channel_Request.pty/.exec`), with custom keyboard layouts (`keyboard_custom_lib`, esc icon asset) and 8 terminal themes.

Conclusion for the rebuild: this bundle is a **UI/UX and feature reference only** (terminal view, themes, keyboard row, server list, SFTP browser, tabs). It contains **no reusable local-Ubuntu technology** — no proot, no emulator, no rootfs, no syscall translation. A local Ubuntu app must be built from a different core (e.g. an iSH-style x86 emulator is wrong-arch; realistic options are a user-mode ARM64 Linux syscall translator à la proot/udocker-style ptrace — unavailable on stock iOS — or a bundled native ARM64 userland with a fake-root layer, or a full-system emulator). That decision belongs to the architecture step; nothing in this bundle de-risks it.

## 2. Bundle metadata

From `Recovered/Metadata/Info.plist`:

| Field | Value |
|---|---|
| CFBundleDisplayName / CFBundleName | `Termux` / `prompt_3` |
| CFBundleIdentifier | `com.fau.sshterminal` |
| Version | 1.0.33 (build 2) |
| MinimumOSVersion (plist) | 10.0 — but binaries say iOS 13.0 (see §3); plist value is stale |
| Device family | iPhone + iPad (1, 2), arm64 required |
| Built with | Xcode 26.5 (DTXcode 2650), iPhoneOS 26.5 SDK |
| Background modes | `fetch`, `remote-notification` |
| File sharing / document browser | enabled (`UIFileSharingEnabled`, `UISupportsDocumentBrowser`) |
| Usage strings | Face ID "to securely authenticate and grant access to the server"; Photo Library "upload images to the server"; Tracking "personalized ads" |
| Query schemes | http, https, mailto |

`GoogleService-Info.plist`: Firebase project `prompt3-7c00a`, storage bucket `prompt3-7c00a.firebasestorage.app`, GCM/sign-in/app-invite enabled, analytics/ads disabled. (API key / sender / app IDs present in file — not reproduced here.)

`AppFrameworkInfo.plist`: standard Flutter `io.flutter.flutter.app`, version 1.0.

Original IPA (per README, not in bundle): also contained `CydiaSubstrate.framework`, `libsubstrate.dylib`, `IPAOMTKWelcome.dylib`, and an embedded `.env` with a credential. Signing/provisioning omitted.

## 3. Mach-O binaries

All three are single-arch **arm64**, `cryptid=0` (decrypted/cracked — App Store encryption removed), each with a code-signature blob.

### 3.1 `Runner` (3,459,495 bytes) — iOS app executable

- Type: executable, PIE, 103 load commands, `LC_BUILD_VERSION` platform iOS, **min iOS 13.0, SDK 26.5**. UUID `1d8dcb8b-b2a8-37f9-9662-53695aa7bb46`. SHA-256 `6480d83b…e9bc`.
- Sections show a Swift + ObjC Flutter host: `__swift5_*` reflection sections, large `__objc_methname` (88 KB) / `__cfstring` (82 KB) — mostly statically linked plugin/Firebase code. Symbol table: 1,329 symbols. Strings include `AppDelegate` (`_TtC6Runner11AppDelegate`), `GeneratedPluginRegistrant`, `FlutterAppDelegate`.
- **Linked embedded frameworks** (the real plugin list): `Flutter`, Firebase suite (`FirebaseCore`, `FirebaseFirestore`(+Internal), `FirebaseMessaging`, `FirebaseInstallations`, `FirebaseAppCheckInterop`, `FirebaseCoreExtension/Internal`, `FirebaseSharedSwift`, `GoogleDataTransport`, `GoogleUtilities`, `grpc`, `grpcpp`, `openssl_grpc`, `absl`, `nanopb`, `leveldb`, `FBLPromises`), `DKImagePickerController`, `DKPhotoGallery`, `SDWebImage`, `SwiftyGif`, `SwiftyStoreKit`, and Flutter plugins `app_tracking_transparency`, `device_info_plus`, `file_picker`, `flutter_keyboard_visibility`, `flutter_local_notifications`, `flutter_native_splash`, **`flutter_pty`**, `flutter_secure_storage`, `in_app_purchase_storekit`, `local_auth_darwin`, `package_info_plus`, `path_provider_foundation`, `rate_my_app`, `share_plus`, `shared_preferences_foundation`, `url_launcher_ios`.
- System: UIKit, Foundation, CoreFoundation, Security, StoreKit, Photos, AVFoundation/AVKit, CoreTelephony, SystemConfiguration, ImageIO; weak: SwiftUI, UserNotifications, LinkPresentation, FileProvider; `libsqlite3`, `libz`, `libc++`, Swift runtime libs.
- **Injection evidence**: after the `LC_CODE_SIGNATURE` load command, three extra `LC_LOAD_DYLIB` commands were appended — `@executable_path/26Termux.dylib`, `@executable_path/libsubstrate.dylib`, `@executable_path/IPAOMTKWelcome.dylib`. Appended load commands after the signature are the classic cracked-IPA tweak-injection pattern; these are **not** part of the original app.

### 3.2 `App` (12,082,371 bytes) — Flutter Dart AOT snapshot

- Type: dylib, ID `@rpath/App.framework/App`, min iOS 13.0 / SDK 26.5, UUID `e9706980-5ac9-3722-9b29-3bf147c04390`. SHA-256 `b3a8db9c…1a9`. Links only `libSystem.B` (normal for Dart AOT).
- Layout: `__TEXT,__text` 6.56 MB (compiled Dart), `__TEXT,__const` 5.32 MB (snapshot/strings), 48-byte `__bss`, 4 symbols. 34,304 strings (≥5 chars) recovered — enough to reconstruct the source tree, routes, and copy, not the logic.
- App source tree (from `package:prompt_3/...` strings, ~148 refs): `main.dart`, `firebase_analytics.dart`, `notification.dart`; `core/{constants, locators (get_it/injectable), routes (auto_route), services, utils, widgets}`; `models/{server, sub_user, tab, item, item_directory, iap_item, help_item}`; `view_models/{home, terminal, tab, setting, common, iap_manager, in_app_purchase}_provider.dart`; `views/{initial_screen, common_screen, Start, Home, main, Terminal, Linux Terminal, Subscription, chat_bot}`.
- Routes seen: `/startScreen`, `/chooseThemeScreen`, `/commonScreen`, `/subscriptionScreen`, `/subscriptionOnboardingScreen`, `/subscriptionAndroidScreen` (rest are auto_route-generated names without literal paths in strings).

### 3.3 `26Termux.dylib` (269,331 bytes) — injected crack tweak, NOT app code

- ID is `/Library/MobileSubstrate/DynamicLibraries/check0ver.dylib`; min iOS 8.0, SDK 16.5; links only system frameworks (UIKit, Foundation, CoreGraphics, Accelerate, AudioToolbox, Network weak). SHA-256 `96bbc122…999`.
- Strings: `Cracked By Check0ver`, `Check0ver_Team`, `TrollStore 2 iPhone Certification Authority`, `SCLAlertView*` (popup UI), `SKPaymentTransaction`, `verifyReceipt`, `latest_receipt_info`, `original_purchase_date`, `PURCHASED`, `/System/Library/CoreServices/SystemVersion.plist` + `ProductVersion`. I.e. a MobileSubstrate tweak that fakes App Store receipt/IAP state (unlocking "Pro") and shows a cracker popup, re-signed for TrollStore-style installation. The "26" prefix suggests an iOS-26-compatibility build of the tweak.
- **Must not be reused** in the new app (functionally and legally); it also explains why this IPA "works" without a subscription.

## 4. Dart/Flutter packages & features

From `package:` URIs in `App` strings (count = string references) cross-checked with `NOTICES.Z` (1.6 MB of license text, ~240 package headers incl. transitive/toolchain) and asset folders:

- **Terminal/SSH core**: `dartssh2` (52) with `pointycastle` (167), `asn1lib`, `pinenacl`, `crypto` for SSH crypto/keys; vendored `xterm_custom_lib` + `xterm` (NOTICES); `flutter_pty` (2); `artistic_multilingual_keyboards` / `virtual_keyboard_multi_language` (NOTICES) behind the custom keyboard.
- **AI**: `dart_openai` (24), `gpt_markdown` (13), `flutter_math_fork` (106, KaTeX), `flutter_html` (33), `flutter_dotenv` (3).
- **Backend**: `cloud_firestore` + platform interfaces (41), `firebase_core`, `firebase_messaging`, `firebase_analytics` (strings only; plist says analytics disabled), `http`.
- **Monetization**: `in_app_purchase` (+StoreKit/Android/platform, 40), `rate_my_app`, `app_tracking_transparency`, `new_version_plus`.
- **State/DI/routing**: `provider`, `get_it`, `injectable`, `auto_route` (25).
- **Storage/security**: `flutter_secure_storage`, `shared_preferences`, `localstorage`, `hive` (NOTICES), `local_auth` (Face ID gate for servers).
- **Notifications**: `awesome_notifications` (28), `flutter_local_notifications`.
- **UI/misc**: `flutter_screenutil`, `google_fonts`, `icons_plus`, `font_awesome_flutter`, `cupertino_icons`, `flutter_svg`, `device_frame`, `modal_bottom_sheet`, `snapping_sheet_2`, `animated_snack_bar`, `animated_text_kit`, `shimmer`, `marquee`, `auto_size_text`, `flutter_rating_bar`, `slidable_button`, `custom_clippers`, `group_button`/`carousel_slider`/`flutter_colorpicker`/`flutter_settings_ui` (NOTICES), `talker` logging, `intl`, `uuid`, `file_picker`, `share_plus`, `url_launcher`, `device_info_plus`, `package_info_plus`, `path_provider`, `clipboard`, `zmodem` (NOTICES — ZMODEM file transfer over the terminal, a nice touch worth copying).

Feature set inferred: saved SSH servers in folders with biometric lock, quick-connect, multi-tab terminal sessions, SFTP file browser (upload/download, permissions, rename/delete, directory info modals), port forwarding string present, server reachability checks + email/push alerts, "cloud Linux terminal" via developer-allocated sub-users, AI assistant chat (GPT-4o-mini, markdown+math rendering), 8 terminal themes, custom extra-keys keyboard, onboarding + theme picker, subscription paywall with trial, rate-my-app prompts, ATT prompt for ads.

## 5. Flutter assets / UI

`flutter_assets/`: 2,189 files. `AssetManifest.bin` (313 KB, StandardMessageCodec) lists `.env` as a bundled asset (confirming the embedded credential) plus all images below. `FontManifest.json`: MaterialIcons, custom `MyFlutterApp` icon font, 15 `icons_plus` families, JetBrainsMono (gpt_markdown), 13 KaTeX families, FontAwesome 3 styles, CupertinoIcons. Shaders: stock Impeller `ink_sparkle`/`stretch_effect` only.

App-owned assets (`assets/`, 4.6 MB):
- Branding: `logo.jpg`, `logo.webp` (1024×1024), `branding.png`, `android_branding(.png|_12.png)`, `android_icon.png`, `icon_app.png`, `icon_1/2.png`, `stack.png`, `esc_icon.png`, `terminal.gif` (actually an MP4).
- **Theme thumbnails** `btn-theme/`: dark, light, fairyfloss, neon, panic-palette, playdate, solarized-dark, solarized-light (191×144 JPGs) — matches the theme-picker screen.
- **Store screenshots bundled in-app**: `screenshots/iphone/screen_1..8.png` (1320×2868) and `screenshots/ipad/screen_1..8.png` — presumably shown on onboarding/paywall. These are the best visual reference for reconstructing screens.
- Package assets (16 MB) are mostly bloat: `icons_plus` ships ~2,000 SVG logos/character icons, KaTeX fonts, snack-bar icons, an `awesome_notifications` **test** image. A rebuild should not copy these wholesale.

Screens (from source paths + routes): Initial/splash → Start/onboarding → Choose Theme → Subscription onboarding/paywall → Main (bottom nav) → Home (server/folder list) → Terminal (tabs) → Linux Terminal (cloud) → SFTP browser → Chat assistant → Settings/theme modals → Terminal help.

## 6. Implications for the new local-Ubuntu app

- Reuse as **reference**: terminal UX (xterm rendering, themes, extra-keys keyboard, tabs), SFTP-style file browser patterns, screenshots/branding layout. Do not reuse: the `.env` credential, Firebase project, OpenAI key flow, subscription logic, `26Termux.dylib`/substrate injection, or the "Termux" name/branding (trademark of the real Termux project; this app is unrelated to it).
- The reference provides **zero** local-Linux runtime. Requirements "Ubuntu 24.04 ARM64, APT, offline, no jailbreak, $0" cannot be met by adapting this code; they hinge entirely on a new execution core and on iOS sandbox rules (no `fork`/`exec` of downloaded binaries, W^X, no ptrace). Any honest plan must state which compromise is chosen (native ARM64 userland with syscall shim vs. full-system emulation vs. reduced "Ubuntu-like" shell) — the bundle does not change that calculus.
- If an SSH client feature is wanted later, `dartssh2` + a maintained xterm package is a proven, license-clean path — that part of this app's design is sound.
