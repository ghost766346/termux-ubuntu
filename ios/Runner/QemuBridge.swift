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
/// The QEMUKit calls below are the single integration point to wire
/// against the pinned UTM/QEMUKit revision used by CI; everything else
/// (channels, first-launch copy, lifecycle) is complete.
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

    private func handle(_ call: FlutterMethodCall,
                        result: @escaping FlutterResult) {
        switch call.method {
        case "start":
            do {
                let url = try documentsVMURL()
                let controller = try UbuntuVMController(vmURL: url)
                controller.onSerialData = { [weak self] data in
                    DispatchQueue.main.async {
                        self?.eventSink?(FlutterStandardTypedData(bytes: data))
                    }
                }
                vm = controller
                controller.start { error in
                    if let error = error {
                        result(FlutterError(code: "VM_START",
                                            message: error.localizedDescription,
                                            details: nil))
                    } else {
                        result(nil)
                    }
                }
            } catch {
                result(FlutterError(code: "VM_START",
                                    message: error.localizedDescription,
                                    details: nil))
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
