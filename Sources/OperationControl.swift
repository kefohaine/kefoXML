import AppKit
import Foundation

final class OperationCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var activeProcess: Process?
    private var cancelHandlers: [UUID: () -> Void] = [:]

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func check() throws {
        if isCancelled { throw XMLConverterError.cancelled }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let process = activeProcess
        let handlers = Array(cancelHandlers.values)
        lock.unlock()
        if let process, process.isRunning { process.terminate() }
        handlers.forEach { $0() }
    }

    func attach(_ process: Process) {
        lock.lock()
        activeProcess = process
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel && process.isRunning { process.terminate() }
    }

    func detach(_ process: Process) {
        lock.lock()
        if activeProcess === process { activeProcess = nil }
        lock.unlock()
    }

    @discardableResult
    func registerCancelHandler(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        let runImmediately = cancelled
        if !runImmediately { cancelHandlers[id] = handler }
        lock.unlock()
        if runImmediately { handler() }
        return id
    }

    func unregisterCancelHandler(_ id: UUID) {
        lock.lock()
        cancelHandlers.removeValue(forKey: id)
        lock.unlock()
    }
}

enum ForegroundTaskRegistry {
    private static let lock = NSLock()
    private static let group = DispatchGroup()
    private static var tasks: [UUID: OperationCancellation] = [:]

    static func register(_ cancellation: OperationCancellation) -> UUID {
        let id = UUID()
        lock.lock()
        tasks[id] = cancellation
        group.enter()
        lock.unlock()
        return id
    }

    static func complete(_ id: UUID) {
        lock.lock()
        let removed = tasks.removeValue(forKey: id) != nil
        lock.unlock()
        if removed { group.leave() }
    }

    static func cancelAll() -> Bool {
        lock.lock()
        let active = Array(tasks.values)
        lock.unlock()
        active.forEach { $0.cancel() }
        return !active.isEmpty
    }

    static func waitForIdle() { group.wait() }
}

final class XMLConverterAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ForegroundTaskRegistry.cancelAll() else { return .terminateNow }
        DispatchQueue.global(qos: .userInitiated).async {
            ForegroundTaskRegistry.waitForIdle()
            DispatchQueue.main.async {
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }
}

extension ForegroundTaskRegistry {
    static func begin(_ cancellation: OperationCancellation) -> UUID { register(cancellation) }
    static func finish(_ id: UUID) { complete(id) }
}
