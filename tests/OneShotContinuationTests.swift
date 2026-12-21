import Dispatch
import Foundation
import NetworkExtension
@testable import EasyTierShared

private enum TestFailure: Error, Equatable {
    case first
    case second
}

@main
struct OneShotContinuationTests {
    static func main() async {
        await testSingleSuccess()
        await testDuplicateSuccessIgnored()
        await testDuplicateErrorIgnored()
        await testSuccessThenLateDuplicateOnMainQueue()
        await testConcurrentDuplicateResumes()
        await testOneShotGateSingleAndDuplicate()
        await testOneShotGateConcurrentClaims()
        await testOneShotCompletionHelper()
        await testOneShotManagersHelper()
        await testOneShotCompletionHandler()
        await testSafelyWrappers()
        print("OneShotContinuationTests: all passed")
    }

    static func testSingleSuccess() async {
        do {
            let value: Int = try await withOneShotCheckedThrowingContinuation(operation: "test.single") { box in
                let first = box.resume(returning: 42)
                precondition(first == true)
            }
            precondition(value == 42)
        } catch {
            preconditionFailure("Unexpected error: \(error)")
        }
    }

    static func testDuplicateSuccessIgnored() async {
        do {
            let value: String = try await withOneShotCheckedThrowingContinuation(operation: "test.dupSuccess") { box in
                precondition(box.resume(returning: "first") == true)
                precondition(box.resume(returning: "second") == false)
                precondition(box.resume(throwing: TestFailure.second) == false)
            }
            precondition(value == "first")
        } catch {
            preconditionFailure("Unexpected error: \(error)")
        }
    }

    static func testDuplicateErrorIgnored() async {
        do {
            let _: Int = try await withOneShotCheckedThrowingContinuation(operation: "test.dupError") { box in
                precondition(box.resume(throwing: TestFailure.first) == true)
                precondition(box.resume(throwing: TestFailure.second) == false)
                precondition(box.resume(returning: 1) == false)
            }
            preconditionFailure("Expected TestFailure.first")
        } catch let err as TestFailure {
            precondition(err == .first)
        } catch {
            preconditionFailure("Unexpected error type: \(error)")
        }
    }

    /// 模拟真机崩溃场景：第一次回调已唤醒并让 await 返回，随后异步队列再次触发回调。
    static func testSuccessThenLateDuplicateOnMainQueue() async {
        let lateBox = LockedBox<OneShotContinuationBox<Void>>()
        do {
            try await withOneShotCheckedThrowingContinuation(operation: "test.lateDup") { box in
                lateBox.set(box)
                DispatchQueue.global().async {
                    precondition(box.resume(returning: ()) == true)
                }
            }
        } catch {
            preconditionFailure("Unexpected error: \(error)")
        }
        // await 已返回后再触发第二次回调（对应崩溃现场 task->ResumeContext == NULL）
        guard let box = lateBox.get() else {
            preconditionFailure("Missing captured box")
        }
        precondition(box.resume(returning: ()) == false)
        precondition(box.resume(throwing: TestFailure.second) == false)
    }

    static func testConcurrentDuplicateResumes() async {
        for _ in 0..<50 {
            let winnerCount = LockedCounter()
            do {
                let value: Int = try await withOneShotCheckedThrowingContinuation(operation: "test.concurrent") { box in
                    for i in 0..<8 {
                        DispatchQueue.global().async {
                            if box.resume(returning: i) {
                                winnerCount.increment()
                            }
                        }
                    }
                }
                precondition((0..<8).contains(value))
            } catch {
                preconditionFailure("Unexpected error: \(error)")
            }
            try? await Task.sleep(for: .milliseconds(5))
            precondition(winnerCount.value == 1)
        }
    }

    static func testOneShotGateSingleAndDuplicate() async {
        let gate = OneShotGate()
        precondition(gate.claim() == true)
        precondition(gate.claim() == false)
    }

    static func testOneShotGateConcurrentClaims() async {
        for _ in 0..<20 {
            let gate = OneShotGate()
            let winners = LockedCounter()
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                if gate.claim() {
                    winners.increment()
                }
            }
            precondition(winners.value == 1)
        }
    }

    static func testOneShotCompletionHelper() async {
        do {
            try await withOneShotCompletion(operation: "test.completion.success") { complete in
                complete(nil)
                complete(TestFailure.second)
            }
        } catch {
            preconditionFailure("Unexpected error: \(error)")
        }

        do {
            try await withOneShotCompletion(operation: "test.completion.error") { complete in
                complete(TestFailure.first)
                complete(nil)
            }
            preconditionFailure("Expected TestFailure.first")
        } catch let error as TestFailure {
            precondition(error == .first)
        } catch {
            preconditionFailure("Unexpected error type: \(error)")
        }

        let lateComplete = LockedBox<((any Error)?) -> Void>()
        do {
            try await withOneShotCompletion(operation: "test.completion.lateDuplicate") { complete in
                lateComplete.set(complete)
                complete(nil)
            }
        } catch {
            preconditionFailure("Unexpected error: \(error)")
        }
        lateComplete.get()?(TestFailure.second)
    }

    static func testOneShotManagersHelper() async {
        do {
            let managers = try await withOneShotManagersContinuation(operation: "test.managers.success") { complete in
                complete([], nil)
                complete(nil, TestFailure.second)
            }
            precondition(managers.isEmpty)
        } catch {
            preconditionFailure("Unexpected error: \(error)")
        }

        do {
            let managers = try await withOneShotManagersContinuation(operation: "test.managers.fallback") { complete in
                complete(nil, nil)
            }
            precondition(managers.isEmpty)
        } catch {
            preconditionFailure("Unexpected error: \(error)")
        }

        do {
            _ = try await withOneShotManagersContinuation(operation: "test.managers.error") { complete in
                complete(nil, TestFailure.first)
                complete([], nil)
            }
            preconditionFailure("Expected TestFailure.first")
        } catch let error as TestFailure {
            precondition(error == .first)
        } catch {
            preconditionFailure("Unexpected error type: \(error)")
        }
    }

    static func testOneShotCompletionHandler() async {
        let count = LockedCounter()
        let handler = oneShotCompletionHandler(operation: "test.handler") { error in
            count.increment()
            guard let error = error as? TestFailure else {
                preconditionFailure("Unexpected error: \(String(describing: error))")
            }
            precondition(error == .first)
        }
        handler(TestFailure.first)
        handler(TestFailure.second)
        handler(nil)
        precondition(count.value == 1)
    }

    /// Drives the public wrappers through a fresh manager subclass so no
    /// existing VPN profile is read or modified. The subclass also returns a
    /// duplicate callback, matching the iOS 27.2.1 behavior we are guarding.
    static func testSafelyWrappers() async {
        let successManager = FakeTunnelManager()
        do {
            try await successManager.saveToPreferencesSafely()
            try await successManager.removeFromPreferencesSafely()
        } catch {
            preconditionFailure("Unexpected error: \(error)")
        }
        precondition(successManager.saveCalls == 1)
        precondition(successManager.removeCalls == 1)

        let failingManager = FakeTunnelManager()
        failingManager.saveBehavior = .failure(TestFailure.first)
        failingManager.removeBehavior = .failure(TestFailure.second)
        do {
            try await failingManager.saveToPreferencesSafely()
            preconditionFailure("Expected TestFailure.first")
        } catch let error as TestFailure {
            precondition(error == .first)
        } catch {
            preconditionFailure("Unexpected error type: \(error)")
        }
        do {
            try await failingManager.removeFromPreferencesSafely()
            preconditionFailure("Expected TestFailure.second")
        } catch let error as TestFailure {
            precondition(error == .second)
        } catch {
            preconditionFailure("Unexpected error type: \(error)")
        }

        // Read-only system call; safe to run without changing VPN preferences.
        _ = try? await NETunnelProviderManager.loadAllFromPreferencesSafely()
    }
}

private final class FakeTunnelManager: NETunnelProviderManager {
    enum Behavior {
        case success
        case failure(any Error)
    }

    var saveBehavior: Behavior = .success
    var removeBehavior: Behavior = .success
    var saveCalls = 0
    var removeCalls = 0

    override func saveToPreferences(completionHandler: (@Sendable ((any Error)?) -> Void)?) {
        saveCalls += 1
        deliver(saveBehavior, to: completionHandler)
    }

    override func removeFromPreferences(completionHandler: (@Sendable ((any Error)?) -> Void)?) {
        removeCalls += 1
        deliver(removeBehavior, to: completionHandler)
    }

    private func deliver(_ behavior: Behavior, to completionHandler: (@Sendable ((any Error)?) -> Void)?) {
        switch behavior {
        case .success:
            completionHandler?(nil)
            completionHandler?(nil)
        case .failure(let error):
            completionHandler?(error)
            completionHandler?(nil)
        }
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T?

    func set(_ value: T) {
        lock.lock()
        storage = value
        lock.unlock()
    }

    func get() -> T? {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
