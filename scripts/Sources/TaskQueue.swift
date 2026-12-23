import Darwin
import Foundation

@MainActor
final class TaskQueue {
  enum Failure: Error { case timedOut, cancelled, invalidOwner, invalidRow, changed }
  enum Turn: Equatable {
    case acquired
    case waiting(Int, UUID?)
    case cancelled
  }
  enum State: String { case waiting, running, paused }

  struct Entry {
    let sequence: Int64
    let id: UUID
    let pid: pid_t
    let birth: UInt64
    var state: State

    init(_ row: [String]) throws {
      guard row.count == 5, let seq = Int64(row[0]), let id = UUID(uuidString: row[1]),
        let pid = pid_t(row[2]), pid > 0, let birth = UInt64(row[3]),
        let state = State(rawValue: row[4])
      else { throw Failure.invalidRow }
      self.sequence = seq
      self.id = id
      self.pid = pid
      self.birth = birth
      self.state = state
    }
  }

  private let db: QueueDatabase
  private let pid = getpid()
  private let birth: UInt64

  static func shared() throws -> TaskQueue {
    // User identity, not the repository, CODEX_HOME or working directory, determines the queue.
    guard let home = getpwuid(getuid())?.pointee.pw_dir else { throw Failure.invalidOwner }
    let directory = URL(filePath: String(cString: home), directoryHint: .isDirectory)
      .appending(path: "Library/Application Support/skydivectx")
    return try TaskQueue(directory: directory)
  }

  init(directory: URL) throws {
    guard let start = Self.processBirth(pid), start > 0 else { throw Failure.invalidOwner }
    birth = start
    db = try QueueDatabase(directory: directory)
  }

  // Detect PID reuse and zombies. An inconclusive OS check must not evict a live owner.
  private static func processBirth(_ pid: pid_t) -> UInt64? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
      return kill(pid, 0) == -1 && errno == ESRCH ? 0 : nil
    }
    if info.pbi_status == SZOMB { return 0 }
    return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
  }

  func enqueue(_ id: UUID) throws -> Int64 {
    try db.execute(
      "INSERT INTO tasks(id,pid,birth,state) VALUES(?,?,?,'waiting')",
      [id.uuidString, String(pid), String(birth)])
    return db.lastSequence
  }

  /// Called only inside a write transaction. A dead sender may have left Skydive running.
  private func liveEntries() throws -> [Entry] {
    let rows = try db.execute("SELECT seq,id,pid,birth,state FROM tasks ORDER BY seq")
    var entries: [Entry] = []
    for row in rows {
      var entry = try Entry(row)
      if entry.state != .paused, let actual = Self.processBirth(entry.pid), actual != entry.birth {
        if entry.state == .waiting {
          try db.execute("DELETE FROM tasks WHERE id=?", [entry.id.uuidString])
          continue
        }
        try db.execute("UPDATE tasks SET state='paused' WHERE id=?", [entry.id.uuidString])
        entry.state = .paused
      }
      entries.append(entry)
    }
    return entries
  }

  func list() throws -> [Entry] {
    try db.transaction { try liveEntries() }
  }

  func claim(_ id: UUID) throws -> Turn {
    try db.transaction {
      let entries = try liveEntries()
      guard let index = entries.firstIndex(where: { $0.id == id }) else { return .cancelled }
      let entry = entries[index]
      guard entry.pid == pid, entry.birth == birth, entry.state == .waiting else {
        throw Failure.invalidOwner
      }
      if index > 0 {
        let head = entries[0]
        return .waiting(index, head.state == .paused ? head.id : nil)
      }
      try db.execute(
        "UPDATE tasks SET state='running' WHERE id=? AND state='waiting'", [id.uuidString])
      guard db.changed else { throw Failure.changed }
      return .acquired
    }
  }

  func acquire(_ id: UUID, timeout: Duration, report: (String) -> Void) async throws {
    let seq = try enqueue(id)
    let deadline = ContinuousClock.now + timeout
    let label = "#\(seq) \(id.uuidString)"
    report("入队 \(label)")
    var last: Turn?
    while ContinuousClock.now < deadline {
      let turn = try claim(id)
      switch turn {
      case .acquired:
        report("执行 \(label)")
        return
      case .cancelled: throw Failure.cancelled
      case .waiting(let ahead, let paused):
        if last != turn {
          report("排队 \(label)，前方 \(ahead) 项。")
          if let paused { report(Self.recoveryMessage(paused)) }
          last = turn
        }
        try await Task.sleep(for: .milliseconds(250))
      }
    }
    guard try cancel(id) else { throw Failure.cancelled }
    throw Failure.timedOut
  }

  func cancel(_ id: UUID) throws -> Bool {
    try db.execute("DELETE FROM tasks WHERE id=? AND state='waiting'", [id.uuidString])
    return db.changed
  }

  func resume(_ id: UUID) throws -> Bool {
    try db.transaction {
      _ = try liveEntries()
      try db.execute("DELETE FROM tasks WHERE id=? AND state='paused'", [id.uuidString])
      return db.changed
    }
  }

  func finish(_ id: UUID) throws {
    try db.execute(
      "DELETE FROM tasks WHERE id=? AND pid=? AND birth=? AND state='running'",
      [id.uuidString, String(pid), String(birth)])
    guard db.changed else { throw Failure.invalidOwner }
  }

  func pause(_ id: UUID) throws {
    try db.execute(
      "UPDATE tasks SET state='paused' WHERE id=? AND pid=? AND birth=? AND state='running'",
      [id.uuidString, String(pid), String(birth)])
    guard db.changed else { throw Failure.invalidOwner }
  }

  static func recoveryMessage(_ id: UUID) -> String {
    "队列已暂停。确认原任务已结束或在 Skydive 点 Stop 后，执行 skydivectx --resume \(id.uuidString)"
  }
}
