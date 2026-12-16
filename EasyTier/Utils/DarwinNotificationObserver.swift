import Foundation

private nonisolated final class DarwinNotificationRegistry: @unchecked Sendable {
    static let shared = DarwinNotificationRegistry()

    private let lock = NSLock()
    private var nextToken: UInt = 1
    private var handlers: [UInt: @MainActor @Sendable () -> Void] = [:]

    func register(_ handler: @escaping @MainActor @Sendable () -> Void) -> UnsafeRawPointer {
        lock.lock()
        let token = nextToken
        nextToken &+= 1
        if nextToken == 0 {
            nextToken = 1
        }
        handlers[token] = handler
        lock.unlock()
        return UnsafeRawPointer(bitPattern: token)!
    }

    func unregister(_ pointer: UnsafeRawPointer) {
        let token = UInt(bitPattern: pointer)
        lock.lock()
        handlers.removeValue(forKey: token)
        lock.unlock()
    }

    func invoke(_ pointer: UnsafeRawPointer) {
        let token = UInt(bitPattern: pointer)
        lock.lock()
        let handler = handlers[token]
        lock.unlock()
        guard let handler else { return }
        Task { @MainActor in
            handler()
        }
    }
}

final class DarwinNotificationObserver {
    private let name: String
    private let observerToken: UnsafeRawPointer

    nonisolated private var cfName: CFNotificationName {
        return CFNotificationName(name as CFString)
    }

    init(name: String, callback: @escaping @MainActor @Sendable () -> Void) {
        self.name = name
        let token = DarwinNotificationRegistry.shared.register(callback)
        self.observerToken = token

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center,
            token,
            { (_, observer, _, _, _) in
                guard let observer else { return }
                DarwinNotificationRegistry.shared.invoke(observer)
            },
            cfName.rawValue,
            nil,
            .deliverImmediately
        )
    }

    deinit {
        DarwinNotificationRegistry.shared.unregister(observerToken)
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterRemoveObserver(center, observerToken, cfName, nil)
    }
}
