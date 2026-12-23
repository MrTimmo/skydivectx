import Foundation

@MainActor
enum QueueTests {
  static func run() async throws {
    let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let first = try TaskQueue(directory: path)
    let second = try TaskQueue(directory: path)
    let a = UUID()
    let b = UUID()
    let c = UUID()
    _ = try first.enqueue(a)
    _ = try second.enqueue(b)
    _ = try second.enqueue(c)
    try check(second.claim(c) == .waiting(2, nil))
    try check(second.claim(b) == .waiting(1, nil))
    try check(first.claim(a) == .acquired)
    try check(!second.cancel(a) && !second.resume(a))
    try check(second.cancel(b))
    try check(second.claim(b) == .cancelled)
    try check(second.claim(c) == .waiting(1, nil))
    try first.pause(a)
    try check(second.claim(c) == .waiting(1, a))
    try check(!second.resume(c) && !second.cancel(a))
    try check(second.resume(a))
    try check(second.claim(c) == .acquired)
    do {
      try await first.acquire(UUID(), timeout: .zero, report: { _ in })
      preconditionFailure("排队超时不得进入执行阶段")
    } catch TaskQueue.Failure.timedOut {}
    try check(first.list().map(\.id) == [c])
    try second.finish(c)
    try check(first.list().isEmpty)
    try FileManager.default.removeItem(at: path)
    print("通过：跨连接 FIFO、取消、活动任务保护、暂停与定向恢复、排队超时清理")
  }

  private static func check(_ passed: Bool, line: UInt = #line) {
    precondition(passed, "排队测试失败", line: line)
  }
}
