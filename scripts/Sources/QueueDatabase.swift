import Foundation
import SQLite3

/// Each invocation owns one connection. Transactions never span desktop operations or sleeps.
final class QueueDatabase {
  struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { "队列数据库错误，\(message)" }
  }

  private let handle: OpaquePointer

  init(directory: URL) throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var metadata = stat()
    guard lstat(directory.path, &metadata) == 0, metadata.st_uid == getuid(),
      metadata.st_mode & S_IFMT == S_IFDIR, metadata.st_mode & 0o077 == 0
    else { throw Failure(message: "队列目录须为当前用户私有目录。") }
    // Foundation may shorten /private/var to /var. SQLite NOFOLLOW checks every component.
    guard let canonical = realpath(directory.path, nil) else {
      throw Failure(message: "无法解析队列目录。")
    }
    defer { free(canonical) }
    let path = String(cString: canonical) + "/queue.sqlite3"
    var connection: OpaquePointer?
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
    guard sqlite3_open_v2(path, &connection, flags, nil) == SQLITE_OK, let connection else {
      let message = String(cString: sqlite3_errmsg(connection))
      sqlite3_close(connection)
      throw Failure(message: message)
    }
    handle = connection
    guard chmod(path, 0o600) == 0 else { throw Failure(message: "无法保护队列文件。") }
    sqlite3_busy_timeout(handle, 5000)
    try execute(
      """
      CREATE TABLE IF NOT EXISTS tasks (
        seq INTEGER PRIMARY KEY AUTOINCREMENT,
        id TEXT UNIQUE NOT NULL,
        pid INTEGER NOT NULL,
        birth INTEGER NOT NULL,
        state TEXT NOT NULL CHECK(state IN ('waiting','running','paused'))
      )
      """)
    try execute(
      """
      CREATE UNIQUE INDEX IF NOT EXISTS one_desktop_owner ON tasks((1)) WHERE state <> 'waiting'
      """)
  }

  deinit { sqlite3_close(handle) }

  func transaction<T>(_ body: () throws -> T) throws -> T {
    try execute("BEGIN IMMEDIATE")
    do {
      let result = try body()
      try execute("COMMIT")
      return result
    } catch {
      if sqlite3_get_autocommit(handle) == 0 { try execute("ROLLBACK") }
      throw error
    }
  }

  var lastSequence: Int64 { sqlite3_last_insert_rowid(handle) }
  var changed: Bool { sqlite3_changes(handle) == 1 }

  @discardableResult
  func execute(_ sql: String, _ arguments: [String] = []) throws -> [[String]] {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw error() }
    defer { sqlite3_finalize(statement) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (index, argument) in arguments.enumerated() {
      guard sqlite3_bind_text(statement, Int32(index + 1), argument, -1, transient) == SQLITE_OK
      else { throw error() }
    }
    var rows: [[String]] = []
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_DONE: return rows
      case SQLITE_ROW:
        rows.append(
          (0..<sqlite3_column_count(statement)).map {
            String(cString: sqlite3_column_text(statement, $0))
          })
      default: throw error()
      }
    }
  }

  private func error() -> Failure {
    Failure(message: String(cString: sqlite3_errmsg(handle)))
  }
}
