import Foundation

/// Exercise the production scheduler without sending events or touching the general pasteboard.
@MainActor
enum QueueProcesses {
  static func worker(_ directory: URL) async throws {
    let queue = try TaskQueue(directory: directory)
    let id = UUID()
    try await queue.acquire(id, timeout: .seconds(20), report: { _ in })
    let slot = directory.appending(path: "desktop")
    guard mkdir(slot.path, 0o700) == 0 else { preconditionFailure("两个进程同时占用桌面") }
    let log = try FileHandle(forWritingTo: directory.appending(path: "order"))
    try log.seekToEnd()
    try log.write(contentsOf: Data("\(id)\n".utf8))
    try log.close()
    if FileManager.default.fileExists(atPath: directory.appending(path: "hold").path) {
      try await Task.sleep(for: .seconds(20))
    }
    precondition(rmdir(slot.path) == 0)
    try queue.finish(id)
  }

  private static func launch(_ path: URL) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    process.arguments = ["--queue-worker", path.path]
    try process.run()
    return process
  }

  private static func until(_ ready: () throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(12)
    while try !ready() {
      precondition(ContinuousClock.now < deadline, "等待子进程超时")
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  static func run() async throws {
    let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let queue = try TaskQueue(directory: path)
    let order = path.appending(path: "order")
    try Data().write(to: order)
    let gate = UUID()
    try await queue.acquire(gate, timeout: .seconds(5), report: { _ in })
    let workers = try (0..<8).map { _ in try launch(path) }
    try await until { try queue.list().count == workers.count + 1 }
    let expected = try queue.list().dropFirst().map { $0.id.uuidString }
    try queue.finish(gate)
    try await until { workers.allSatisfy { !$0.isRunning } }
    precondition(workers.allSatisfy { $0.terminationStatus == 0 })
    let actual = try String(contentsOf: order, encoding: .utf8).split(separator: "\n").map(
      String.init)
    precondition(actual == expected, "执行顺序与入队顺序不符")

    try Data().write(to: path.appending(path: "hold"))
    let owner = try launch(path)
    try await until { try queue.list().first?.state == .running }
    let waiter = try launch(path)
    try await until { try queue.list().count == 2 }
    let before = try queue.list()
    precondition(kill(waiter.processIdentifier, SIGKILL) == 0)
    waiter.waitUntilExit()
    let remaining = try queue.list()
    precondition(remaining.count == 1 && remaining[0].state == .running)
    precondition(kill(owner.processIdentifier, SIGKILL) == 0)
    owner.waitUntilExit()
    let fresh = try TaskQueue(directory: path)
    let next = UUID()
    _ = try fresh.enqueue(next)
    let blocked = try fresh.claim(next)
    precondition(blocked == .waiting(1, before[0].id))
    let resumed = try fresh.resume(before[0].id)
    let turn = try fresh.claim(next)
    precondition(resumed && turn == .acquired)
    try fresh.finish(next)
    try FileManager.default.removeItem(at: path)
    print("通过：8 个进程按入队顺序独占执行、等待者退出清理、执行者崩溃后暂停和恢复")
  }
}
