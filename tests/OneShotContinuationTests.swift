import Dispatch
import Foundation
import EasyTierShared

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
