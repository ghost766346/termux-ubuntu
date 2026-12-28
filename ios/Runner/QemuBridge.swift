import Flutter
import Foundation

/// Native bridge between the Flutter terminal UI and the QEMU VM.
///
/// Integration contract (see docs/INTEGRATION.md):
/// - The macOS CI build embeds the trimmed UTM `ios-tci-arm64` sysroot
///   frameworks (QEMU aarch64-softmmu built with
///   --enable-tcg-threaded-interpreter: TCG without JIT, no private
///   entitlements, free-signing/Sideloadly safe) plus QEMUKit.
/// - `Ubuntu.utm` (config.plist + disk image + seed ISO) ships in the app
///   bundle Resources and is copied to Documents on first launch so the
///   disk persists across re-signing with the same bundle ID.
/// - Serial console (guest ttyAMA0) bytes are forwarded both ways:
///   Flutter -> "write" method -> QEMU serial stdin;
///   QEMU serial stdout -> EventChannel -> xterm view.
///
/// The VM itself is UbuntuVMController (QEMUKit QMP + dlopen'ed
/// qemu-aarch64-softmmu + FIFO pipe serial). This file is only the
/// Flutter channel plumbing and the first-launch bundle copy.
final class QemuBridge: NSObject, FlutterStreamHandler {
    private var eventSink: FlutterEventSink?
    private var vm: UbuntuVMController?

    static func register(with registrar: FlutterPluginRegistrar) {
        let bridge = QemuBridge()
        let method = FlutterMethodChannel(
            name: "termux_ubuntu/qemu", binaryMessenger: registrar.messenger())
        let events = FlutterEventChannel(
            name: "termux_ubuntu/qemu_serial", binaryMessenger: registrar.messenger())
        events.setStreamHandler(bridge)
        method.setMethodCallHandler { call, result in
            bridge.handle(call, result: result)
        }
        // Keep the bridge alive for the app's lifetime.
        objc_setAssociatedObject(registrar, "qemuBridge", bridge,
                                 .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    func onListen(withArguments arguments: Any?,
                  eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        eventSink = events
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        eventSink = nil
        return nil
    }

    private func documentsVMURL() throws -> URL {
        let docs = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        let dest = docs.appendingPathComponent("Ubuntu.utm")
        if !FileManager.default.fileExists(atPath: dest.path) {
            guard let src = Bundle.main.url(
                forResource: "Ubuntu", withExtension: "utm") else {
                throw NSError(domain: "QemuBridge", code: 1, userInfo: [
                    NSLocalizedDescriptionKey:
                        "Ubuntu.utm missing from app bundle"])
            }
            try FileManager.default.copyItem(at: src, to: dest)
        }
        return dest
    }

    private func diag(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.eventSink?(FlutterStandardTypedData(
                bytes: Data("[diag] \(message)\r\n".utf8)))
        }
    }

    private func startVM(cpus: Int, result: @escaping FlutterResult) {
        do {
            diag("preparing VM bundle (first launch copies ~1.3 GB disk)")
            let url = try documentsVMURL()
            diag("VM bundle copy done")
            let controller = try UbuntuVMController(vmURL: url)
            controller.onSerialData = { [weak self] data in
                DispatchQueue.main.async {
                    self?.eventSink?(FlutterStandardTypedData(bytes: data))
                }
            }
            vm = controller
            controller.start(cpus: cpus) { error in
                DispatchQueue.main.async {
                    if let error = error {
                        result(FlutterError(code: "VM_START",
                                            message: error.localizedDescription,
                                            details: nil))
                    } else {
                        result(nil)
                    }
                }
            }
        } catch {
            DispatchQueue.main.async {
                result(FlutterError(code: "VM_START",
                                    message: error.localizedDescription,
                                    details: nil))
            }
        }
    }

    private func handle(_ call: FlutterMethodCall,
                        result: @escaping FlutterResult) {
        switch call.method {
        case "start":
            // First launch copies the ~2.8 GB VM bundle to Documents;
            // keep that off the main thread.
            let cpus = (call.arguments as? [String: Any])?["cpus"] as? Int ?? 2
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                self.startVM(cpus: cpus == 1 ? 1 : 2, result: result)
            }
        case "stop":
            vm?.stop()
            vm = nil
            result(nil)
        case "write":
            if let args = call.arguments as? [String: Any],
               let data = args["data"] as? FlutterStandardTypedData {
                vm?.writeSerial(data.data)
            }
            result(nil)
        case "resize":
            if let args = call.arguments as? [String: Any],
               let cols = args["cols"] as? Int,
               let rows = args["rows"] as? Int {
                vm?.resizeSerial(cols: cols, rows: rows)
            }
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }
}
