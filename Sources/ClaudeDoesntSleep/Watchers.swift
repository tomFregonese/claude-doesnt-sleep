import AppKit
import Foundation
import IOKit
import IOKit.ps

/// Calls `onChange` on every event that can change the decision, so nothing polls fast:
/// lid (IOKit), power source, thermal state, displays, wake, screen wake, session files.
final class Watchers {
    private let onChange: () -> Void
    private let onScreenWake: () -> Void
    private var notifyPort: IONotificationPortRef?
    private var lidNotifier: io_object_t = 0
    private var powerSource: CFRunLoopSource?
    private var dirSource: DispatchSourceFileSystemObject?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    /// kIOPMMessageClamshellStateChange = iokit_family_msg(sub_iokit_powermanagement, 0x100).
    private static let clamshellMessage: UInt32 = 0xE003_4100

    init(onChange: @escaping () -> Void, onScreenWake: @escaping () -> Void) {
        self.onChange = onChange
        self.onScreenWake = onScreenWake
    }

    func start() {
        startLid()
        startPower()
        startSessionsDirectory()
        let nc = NotificationCenter.default
        let ws = NSWorkspace.shared.notificationCenter
        observe(nc, ProcessInfo.thermalStateDidChangeNotification) { [weak self] in self?.onChange() }
        observe(nc, NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.onChange() }
        observe(ws, NSWorkspace.didWakeNotification) { [weak self] in self?.onChange() }
        observe(ws, NSWorkspace.screensDidWakeNotification) { [weak self] in self?.onScreenWake() }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ block: @escaping () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in block() }
        observers.append((center, token))
    }

    private func startLid() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rootDomain != 0 else { return }
        defer { IOObjectRelease(rootDomain) }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        IOServiceAddInterestNotification(port, rootDomain, kIOGeneralInterest, { refcon, _, messageType, _ in
            guard let refcon, messageType == Watchers.clamshellMessage else { return }
            Unmanaged<Watchers>.fromOpaque(refcon).takeUnretainedValue().onChange()
        }, refcon, &lidNotifier)
    }

    private func startPower() {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let src = IOPSNotificationCreateRunLoopSource({ refcon in
            guard let refcon else { return }
            Unmanaged<Watchers>.fromOpaque(refcon).takeUnretainedValue().onChange()
        }, refcon)?.takeRetainedValue() else { return }
        powerSource = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
    }

    private func startSessionsDirectory() {
        try? FileManager.default.createDirectory(at: Paths.sessions, withIntermediateDirectories: true)
        let fd = open(Paths.sessions.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak self] in self?.onChange() }
        src.setCancelHandler { close(fd) }
        src.resume()
        dirSource = src
    }
}
