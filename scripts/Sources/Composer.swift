import Foundation

@MainActor
struct Composer {
  enum Submission { case manual, review, unconfirmed, posted }
  let read: () -> String?
  let fill: (String) async throws -> Void
  let send: () async throws -> Bool

  func submit(_ prompt: String) async throws -> Submission {
    guard read() == "" else { return .manual }
    try await fill(prompt)
    try await Task.sleep(for: .milliseconds(200))
    let draft = read()
    if draft == "" { return .manual }
    guard draft == prompt, try await send() else { return .review }
    try await Task.sleep(for: .milliseconds(350))
    return read() == prompt ? .unconfirmed : .posted
  }
}
