import Foundation

struct ContextRequest {
  static let byteLimit = 8192
  let question: String
  let id = UUID()
  let reportBy: Int
  private(set) var deadline = "HH:mm:ss"
  var start: String { "SKY-\(id.uuidString)" }
  var end: String { "END-\(id.uuidString)" }

  init(question: String, reportBy: Int = 90) throws {
    guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !question.contains("\0")
    else {
      throw Failure.invalidQuestion
    }
    self.question = question
    self.reportBy = reportBy
    guard prompt.utf8.count <= Self.byteLimit else {
      throw Failure.tooLong(prompt.utf8.count, availableBytes)
    }
  }

  enum Failure: Error {
    case invalidQuestion
    case tooLong(Int, Int)
  }

  var availableBytes: Int { Self.byteLimit - (prompt.utf8.count - question.utf8.count) }
  var sizeSummary: String {
    "Skydive 完整提示词 \(prompt.utf8.count)/\(Self.byteLimit) 字节（UTF-8），本次正文可用 \(availableBytes) 字节。"
  }

  /// Fill the fixed-width time only at the front of the queue, so the preview has the exact size.
  func scheduled(at start: Date) -> Self {
    var copy = self
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm:ss"
    copy.deadline = formatter.string(from: start.addingTimeInterval(Double(reportBy)))
    return copy
  }

  var prompt: String {
    """
    \(question)

    本轮独立执行，不沿用其他任务的目标或授权。最迟在本机时间 \(deadline) 前回传（本轮 \(reportBy) 秒，预留最后 \(max(1, reportBy / 5)) 秒整理）。完成即回传，不等到期。若时间不足、无法判断剩余时间或受阻，停止新操作，立即以【阶段回传】开头写明已确认结论、证据、缺口和建议下一步。没有证据也说明阻塞，不猜测。
    最后一步将结果一次性复制到本机系统剪贴板，省略凭据，不发送给其他应用。使用纯文本，首行只写 \(start)，中间写结果，末行只写 \(end)。复制后立即停止，不继续后台操作。
    """
  }

  func response(from text: String) -> String? {
    guard text.utf8.count <= 65_536 else { return nil }
    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let lines = normalized.components(separatedBy: "\n")
    guard lines.count >= 3, lines.first == start, lines.last == end else { return nil }
    let body = lines.dropFirst().dropLast().joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !body.isEmpty, !body.contains(start), !body.contains(end) else { return nil }
    let forbidden = CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\n\t"))
    guard body.rangeOfCharacter(from: forbidden) == nil else { return nil }
    return body
  }
}
