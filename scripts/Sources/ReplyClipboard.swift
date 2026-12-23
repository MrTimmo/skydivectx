import AppKit

@MainActor
struct ReplyClipboard {
  enum Failure: Error { case copyFailed, timeout }
  private let board: NSPasteboard
  private var lastChange: Int

  init(_ board: NSPasteboard = .general) {
    self.board = board
    lastChange = board.changeCount
  }

  func copyPrompt(_ request: ContextRequest) throws {
    board.clearContents()
    guard board.setString(request.prompt, forType: .string) else { throw Failure.copyFailed }
  }

  mutating func read(_ request: ContextRequest) -> String? {
    let change = board.changeCount
    guard change != lastChange else { return nil }
    guard let text = board.string(forType: .string) else { return nil }
    lastChange = change
    return request.response(from: text)
  }

  mutating func wait(for request: ContextRequest, timeout: Duration) async throws -> String {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if let response = read(request) { return response }
      try await Task.sleep(for: .milliseconds(200))
    }
    throw Failure.timeout
  }
}
