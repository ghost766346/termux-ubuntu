import Darwin
import Foundation
import QEMUKit
import QEMUKitInternal

/// Real Ubuntu 24.04 ARM64 VM controller: QEMU aarch64-softmmu from the
/// UTM `ios` sysroot (TCG with JIT, enabled per-launch by StikDebug +
/// LocalDevVPN, legacy.js script on iOS 26/27 TXM devices), launched
/// in-process exactly the way UTM does it:
/// dlopen `qemu-aarch64-softmmu.framework`, dlsym
/// `qemu_init`/`qemu_main_loop`/`qemu_cleanup`, run on a dedicated
/// pthread (adapted from UTM's Apache-2.0 UTMProcess/UTMQemuSystem).
///
/// QEMUKit (SPM, pinned) provides QMP only; it has no launcher. Serial
/// console and QMP both travel over FIFO pipes (`-chardev pipe,...`),
/// the same mechanism UTM uses for QMP in remote mode, instead of
/// UTM's SPICE spiceport terminal (which would drag in CocoaSpice,
/// GStreamer and the whole display stack to move terminal bytes).
///
/// Lifecycle constraints inherited from iOS/UTM SE:
/// - QEMU can be launched only once per process. After the guest powers
///   off (or QMP quit), the app must be relaunched to boot again.
/// - `stop()` is a guest ACPI powerdown via QMP, not a thread kill;
///   the QEMU thread cannot be force-stopped in-process.
final class UbuntuVMController: NSObject {
    var onSerialData: ((Data) -> Void)?

    private let vmURL: URL
    private let qemuVM = QEMUVirtualMachine()
    private var launcher: QemuLauncher?
    private var pipeInterface: PipeInterface?
    private var started = false
    private static var processLaunchedQemu = false

    /// - Parameter vmURL: `Ubuntu.utm` bundle in Documents, containing
    ///   `config.plist`, `Data/ubuntu.qcow2` and `Data/efi_vars.fd`
    ///   (efi_vars is seeded from the bundle template on first boot).
    init(vmURL: URL) throws {
        self.vmURL = vmURL
        super.init()
    }

    private var dataURL: URL { vmURL.appendingPathComponent("Data", isDirectory: true) }
    private var diskURL: URL { dataURL.appendingPathComponent("ubuntu.qcow2") }
    private var efiVarsURL: URL { dataURL.appendingPathComponent("efi_vars.fd") }

    /// Short paths: FIFO/socket paths must stay well under sun_len.
    private var runDirURL: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("tu-vm", isDirectory: true)
    }

    func start(cpus: Int = 2, completion: @escaping (Error?) -> Void) {
        guard !started else { completion(nil); return }
        guard !Self.processLaunchedQemu else {
            completion(Self.error(
                "Ubuntu already ran in this app session. " +
                "Force-quit and relaunch the app to boot again " +
                "(QEMU on iOS can start only once per process)."))
            return
        }
        // JIT build: QEMU has no interpreter fallback. Without a
        // debugger attached (StikDebug), split-wx JIT cannot start;
        // refuse cleanly instead of burning the once-per-process
        // QEMU launch. P_TRACED (not CS_DEBUGGED, which stays set
        // after detach) is the live-attach signal QEMU itself checks.
        guard Self.isDebuggerAttached() else {
            completion(Self.error(
                "JIT not enabled. Turn on LocalDevVPN, open StikDebug, " +
                "Enable JIT for Termux Ubuntu (script: legacy.js), " +
                "then tap Start. The interpreter build (ipa-v1.0) " +
                "works without StikDebug."))
            return
        }
        started = true
        Task {
            do {
                try await startAsync(cpus: cpus)
                completion(nil)
            } catch {
                started = false
                completion(error)
            }
        }
    }

    private func log(_ message: String) {
        onSerialData?(Data("[diag] \(message)\r\n".utf8))
    }

    private func startAsync(cpus: Int) async throws {
        let fm = FileManager.default
        log("start: VM bundle ready at \(vmURL.lastPathComponent)")
        guard fm.fileExists(atPath: diskURL.path) else {
            throw Self.error("Ubuntu disk missing at \(diskURL.path)")
        }
        // QEMU data files (edk2 firmware, keymaps, ...) ship as the
        // `qemu` folder resource (sysroot share/qemu), as in UTM.
        guard let qemuShareURL = Bundle.main.url(forResource: "qemu", withExtension: nil) else {
            throw Self.error("qemu resource folder missing from app bundle")
        }
        let efiCodeURL = qemuShareURL.appendingPathComponent("edk2-aarch64-code.fd")
        guard fm.fileExists(atPath: efiCodeURL.path) else {
            throw Self.error("edk2-aarch64-code.fd missing from qemu resources")
        }
        // Seed writable UEFI variables once from the template
        // (note UTM's asymmetry: aarch64 code, arm vars template).
        if !fm.fileExists(atPath: efiVarsURL.path) {
            let template = qemuShareURL.appendingPathComponent("edk2-arm-vars.fd")
            guard fm.fileExists(atPath: template.path) else {
                throw Self.error("edk2-arm-vars.fd missing from qemu resources")
            }
            try fm.createDirectory(at: dataURL, withIntermediateDirectories: true)
            try fm.copyItem(at: template, to: efiVarsURL)
        }
        try? fm.removeItem(at: runDirURL)
        try fm.createDirectory(at: runDirURL, withIntermediateDirectories: true)

        let qmpBase = runDirURL.appendingPathComponent("qmp")
        let serialBase = runDirURL.appendingPathComponent("serial0")
        let interface = PipeInterface(
            monitorBaseURL: qmpBase,
            serialBaseURL: serialBase,
            onSerialData: { [weak self] data in self?.onSerialData?(data) })
        try interface.preparePipes()
        interface.onLog = { [weak self] message in self?.log(message) }
        pipeInterface = interface
        log("pipes created, launching QEMU")

        let arguments = Self.arguments(
            qemuShareURL: qemuShareURL,
            efiCodeURL: efiCodeURL,
            efiVarsURL: efiVarsURL,
            diskURL: diskURL,
            qmpBaseURL: qmpBase,
            serialBaseURL: serialBase, cpus: cpus)
        let launcher = QemuLauncher(arguments: arguments, currentDirectoryURL: runDirURL)
        launcher.onLog = { [weak self] message in self?.log(message) }
        self.launcher = launcher

        await qemuVM.setDelegate(self)
        Self.processLaunchedQemu = true
        try await qemuVM.start(launcher: launcher, interface: interface)
        log("QMP connected")
        // argv contains -S (startup paused, as UTM does); release it
        // once QMP is connected so boot begins with serial attached.
        // A nil monitor here would leave the guest paused forever
        // with no output, so fail loudly instead of silently.
        guard let monitor = await qemuVM.monitor else {
            throw Self.error("QMP monitor missing after start; guest left paused")
        }
        try await monitor.continueBoot()
        log("continueBoot sent, guest running")
    }

    /// True while a debugger (StikDebug) is attached: P_TRACED flag
    /// from sysctl KERN_PROC_PID, same check QEMU's split-wx path uses.
    static func isDebuggerAttached() -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let rc = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard rc == 0 else { return false }
        return (info.kp_proc.p_flag & 0x0000_0800) != 0 // P_TRACED
    }

    /// Headless serial-only argv, mirroring UTM's generated arguments
    /// for aarch64 virt + UEFI + virtio disk + slirp, with SPICE
    /// replaced by pipe chardevs. Guest console is ttyAMA0 (PL011).
    static func arguments(qemuShareURL: URL, efiCodeURL: URL, efiVarsURL: URL,
                          diskURL: URL, qmpBaseURL: URL, serialBaseURL: URL, cpus: Int = 2) -> [String] {
        [
            "-L", qemuShareURL.path,
            "-S",
            "-nodefaults",
            "-vga", "none",
            "-display", "none",
            "-chardev", "pipe,id=qmp0,path=\(qmpBaseURL.path)",
            "-mon", "chardev=qmp0,mode=control",
            "-chardev", "pipe,id=term0,path=\(serialBaseURL.path)",
            "-serial", "chardev:term0",
            "-cpu", "cortex-a72",
            "-smp", "cpus=\(cpus),sockets=1,cores=\(cpus),threads=1",
            "-machine", "virt,virtualization=on,gic-version=3",
            "-accel", "tcg,tb-size=256,split-wx=on",
            "-m", "1536",
            "-drive", "if=pflash,format=raw,unit=0,file.filename=\(efiCodeURL.path),file.locking=off,readonly=on",
            "-drive", "if=pflash,unit=1,file.filename=\(efiVarsURL.path),file.locking=off",
            "-device", "virtio-blk-pci,drive=drive0,bootindex=0",
            "-drive", "if=none,media=disk,id=drive0,format=qcow2,file.filename=\(diskURL.path),discard=unmap,detect-zeroes=unmap",
            "-device", "virtio-net-pci,mac=52:54:00:12:34:56,netdev=net0",
            "-netdev", "user,id=net0,hostfwd=tcp::2222-:22,hostfwd=tcp::8080-:8080,hostfwd=tcp::8000-:8000,hostfwd=tcp::3000-:3000,hostfwd=tcp::5000-:5000",
            "-device", "virtio-rng-pci",
            "-device", "virtio-balloon-pci",
            "-name", "ubuntu",
        ]
    }

    /// Guest ACPI powerdown via QMP. The QEMU thread then exits on its
    /// own; relaunching the app is required to boot again.
    func stop() {
        Task {
            if let monitor = await qemuVM.monitor {
                try? await monitor.qemuPowerDown()
            }
        }
    }

    func writeSerial(_ data: Data) {
        pipeInterface?.writeSerial(data)
    }

    /// Serial console has no window size; the guest tty size is set by
    /// the login shell / `stty`. Kept for the bridge contract.
    func resizeSerial(cols: Int, rows: Int) {}

    static func error(_ message: String) -> NSError {
        NSError(domain: "UbuntuVMController", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}

extension UbuntuVMController: QEMUVirtualMachineDelegate {
    func qemuVMDidStart(_ qemuVM: QEMUVirtualMachine) {}
    func qemuVMWillStop(_ qemuVM: QEMUVirtualMachine) {}
    func qemuVMDidStop(_ qemuVM: QEMUVirtualMachine) {
        onSerialData?(Data("\r\n[Ubuntu powered off. Relaunch the app to boot again.]\r\n".utf8))
    }
    func qemuVM(_ qemuVM: QEMUVirtualMachine, didError error: any Error) {
        onSerialData?(Data("\r\n[VM error: \(error.localizedDescription)]\r\n".utf8))
    }
    func qemuVM(_ qemuVM: QEMUVirtualMachine, didCreatePttyDevice path: String, label: String) {}
}

// MARK: - QEMU launcher (dlopen, in-thread; adapted from UTMProcess)

private final class QemuLauncher: NSObject, QEMULauncher {
    weak var launcherDelegate: QEMULauncherDelegate?
    var logging: QEMULogging?
    var onLog: ((String) -> Void)?

    private let arguments: [String]
    private let currentDirectoryURL: URL
    private var qemuThread: pthread_t?

    private typealias QemuInit = @convention(c) (Int32, UnsafePointer<UnsafePointer<CChar>?>?, UnsafePointer<UnsafePointer<CChar>?>?) -> Int32
    private typealias QemuMainLoop = @convention(c) () -> Void
    private typealias QemuCleanup = @convention(c) () -> Void
    private var qemuInit: QemuInit?
    private var qemuMainLoop: QemuMainLoop?
    private var qemuCleanup: QemuCleanup?

    init(arguments: [String], currentDirectoryURL: URL) {
        self.arguments = arguments
        self.currentDirectoryURL = currentDirectoryURL
        super.init()
    }

    func startQemu(completion: @escaping (Error?) -> Void) {
        guard let frameworksURL = Bundle.main.privateFrameworksURL else {
            completion(UbuntuVMController.error("Frameworks directory missing"))
            return
        }
        let dylibURL = frameworksURL
            .appendingPathComponent("qemu-aarch64-softmmu.framework/qemu-aarch64-softmmu")
        guard let handle = dlopen(dylibURL.path, RTLD_LOCAL | RTLD_FIRST) else {
            let message = dlerror().map { String(cString: $0) } ?? "dlopen failed"
            completion(UbuntuVMController.error(
                "Cannot load qemu-aarch64-softmmu.framework: \(message)"))
            return
        }
        guard let initSym = dlsym(handle, "qemu_init"),
              let loopSym = dlsym(handle, "qemu_main_loop"),
              let cleanupSym = dlsym(handle, "qemu_cleanup") else {
            completion(UbuntuVMController.error("qemu_init/qemu_main_loop/qemu_cleanup not found"))
            return
        }
        qemuInit = unsafeBitCast(initSym, to: QemuInit.self)
        qemuMainLoop = unsafeBitCast(loopSym, to: QemuMainLoop.self)
        qemuCleanup = unsafeBitCast(cleanupSym, to: QemuCleanup.self)

        // QEMU calls exit() on fatal errors / guest shutdown paths;
        // intercept it on the QEMU thread like UTMProcess does, so the
        // app survives and can report the exit.
        let retained = Unmanaged.passRetained(self)
        var attr = pthread_attr_t()
        pthread_attr_init(&attr)
        pthread_attr_set_qos_class_np(&attr, QOS_CLASS_USER_INTERACTIVE, 0)
        var thread: pthread_t?
        let rc = pthread_create(&thread, &attr, { context in
            let launcher = Unmanaged<QemuLauncher>.fromOpaque(context).takeRetainedValue()
            launcher.runQemu()
            return nil
        }, retained.toOpaque())
        pthread_attr_destroy(&attr)
        guard rc == 0 else {
            retained.release()
            completion(UbuntuVMController.error("pthread_create failed: \(rc)"))
            return
        }
        qemuThread = thread
        onLog?("dlopen ok, QEMU thread started")
        completion(nil)
    }

    private func runQemu() {
        // atexit handler runs on whichever thread calls exit(); only
        // intercept the QEMU thread.
        let qemuThreadId = pthread_self()
        _ = atexit_b {
            if pthread_equal(pthread_self(), qemuThreadId) != 0 {
                pthread_exit(nil)
            }
        }
        setenv("TMPDIR", FileManager.default.temporaryDirectory.path, 1)
        setenv("XDG_RUNTIME_DIR", currentDirectoryURL.path, 1)
        chdir(currentDirectoryURL.path)

        let argvStrings = ["qemu-aarch64-softmmu"] + arguments
        let envStrings = ["TMPDIR=\(FileManager.default.temporaryDirectory.path)",
                          "XDG_RUNTIME_DIR=\(currentDirectoryURL.path)"]
        var argv: [UnsafePointer<CChar>?] = argvStrings.map { strdup($0).map { UnsafePointer($0) } }
        argv.append(nil)
        var envp: [UnsafePointer<CChar>?] = envStrings.map { strdup($0).map { UnsafePointer($0) } }
        envp.append(nil)
        defer {
            argv.forEach { free(UnsafeMutablePointer(mutating: $0)) }
            envp.forEach { free(UnsafeMutablePointer(mutating: $0)) }
        }
        let ret = qemuInit!(Int32(argvStrings.count), &argv, &envp)
        onLog?("qemu_init returned \(ret)")
        if ret == 0 {
            qemuMainLoop!()
            qemuCleanup!()
        }
        launcherDelegate?.qemuLauncher(self, didExitWithExitCode: Int(ret), message: nil)
    }

    /// In-thread QEMU cannot be force-stopped; shutdown is QMP
    /// powerdown/quit (see UbuntuVMController.stop()).
    func stopQemu() {}
}

// MARK: - Pipe interface for QMP + serial (adapted from UTMPipeInterface)

private final class PipeInterface: NSObject, QEMUInterface {
    weak var connectDelegate: QEMUInterfaceConnectDelegate?

    private let monitorBaseURL: URL
    private let serialBaseURL: URL
    private let onSerialData: (Data) -> Void
    private let ioQueue = DispatchQueue(label: "termux-ubuntu.pipe-interface")
    private var monitorPort: Port?
    private var serialReadHandle: FileHandle?
    private var serialWriteHandle: FileHandle?
    private var sawFirstSerialByte = false
    var onLog: ((String) -> Void)?

    init(monitorBaseURL: URL, serialBaseURL: URL,
         onSerialData: @escaping (Data) -> Void) {
        self.monitorBaseURL = monitorBaseURL
        self.serialBaseURL = serialBaseURL
        self.onSerialData = onSerialData
        super.init()
    }

    private func pipeURLs(_ base: URL) -> (in: URL, out: URL) {
        (base.appendingPathExtension("in"), base.appendingPathExtension("out"))
    }

    /// Must run before QEMU starts: QEMU opens `<path>.in` for reading
    /// and `<path>.out` for writing and expects the FIFOs to exist.
    func preparePipes() throws {
        for base in [monitorBaseURL, serialBaseURL] {
            for url in [pipeURLs(base).in, pipeURLs(base).out] {
                try? FileManager.default.removeItem(at: url)
                guard mkfifo(url.path, S_IRUSR | S_IWUSR) == 0 else {
                    throw UbuntuVMController.error(
                        "mkfifo failed for \(url.path): errno \(errno)")
                }
            }
        }
    }

    func connect() throws {
        ioQueue.async { [self] in
            do {
                // Blocking opens rendezvous with QEMU; order matters
                // (read end first), same as UTMPipeInterface.
                let qmp = pipeURLs(monitorBaseURL)
                let qmpRead = try FileHandle(forReadingFrom: qmp.out)
                let qmpWrite = try FileHandle(forWritingTo: qmp.in)
                let port = Port(readPipe: qmpRead, writePipe: qmpWrite)
                monitorPort = port

                let serial = pipeURLs(serialBaseURL)
                // MUST retain serialReadHandle: a local FileHandle
                // deallocates when this closure exits, closing the
                // FIFO read end and silently discarding all guest
                // serial output (the original silent-boot bug).
                serialReadHandle = try FileHandle(forReadingFrom: serial.out)
                serialWriteHandle = try FileHandle(forWritingTo: serial.in)
                serialReadHandle?.readabilityHandler = { [weak self] handle in
                    let data = handle.availableData
                    if !data.isEmpty {
                        if self?.sawFirstSerialByte == false {
                            self?.sawFirstSerialByte = true
                            self?.onLog?("first serial byte received")
                        }
                        self?.onSerialData(data)
                    }
                }
                onLog?("pipes connected (QMP + serial)")
                connectDelegate?.qemuInterface(self, didCreateMonitorPort: port)
            } catch {
                connectDelegate?.qemuInterface(
                    self, didErrorWithMessage: error.localizedDescription)
            }
        }
    }

    func disconnect() {
        // Unblock any stuck FIFO opens, then remove the pipes.
        for base in [monitorBaseURL, serialBaseURL] {
            _ = try? FileHandle(forUpdating: pipeURLs(base).in)
            _ = try? FileHandle(forUpdating: pipeURLs(base).out)
        }
        ioQueue.sync {
            for base in [monitorBaseURL, serialBaseURL] {
                try? FileManager.default.removeItem(at: pipeURLs(base).in)
                try? FileManager.default.removeItem(at: pipeURLs(base).out)
            }
            monitorPort = nil
            serialReadHandle?.readabilityHandler = nil
            serialReadHandle = nil
            serialWriteHandle = nil
        }
    }

    func writeSerial(_ data: Data) {
        ioQueue.async { [weak self] in
            self?.serialWriteHandle?.write(data)
        }
    }

    private final class Port: NSObject, QEMUPort {
        private let readPipe: FileHandle
        private let writePipe: FileHandle
        var readDataHandler: readDataHandler_t?
        var errorHandler: errorHandler_t?
        var disconnectHandler: disconnectHandler_t?
        let isOpen: Bool = true

        init(readPipe: FileHandle, writePipe: FileHandle) {
            self.readPipe = readPipe
            self.writePipe = writePipe
            super.init()
            readPipe.readabilityHandler = { [weak self] handle in
                self?.readDataHandler?(handle.availableData)
            }
        }

        func write(_ data: Data) {
            writePipe.write(data)
        }
    }
}
