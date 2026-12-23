import AppKit

@main
enum ContextTests {
  @MainActor
  static func main() async throws {
    if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--queue-worker" {
      try await QueueProcesses.worker(URL(filePath: CommandLine.arguments[2]))
      return
    }
    let question = "  请在当前应用里查找「我的项目」\n保留引号 \"$X\"、空格和表情 📋  "
    let request = try ContextRequest(question: question)
    let prompt = request.prompt
    precondition(prompt.hasPrefix(question + "\n\n"))
    func instructions(_ task: ContextRequest) -> String {
      String(task.prompt.dropFirst(task.question.count))
        .replacingOccurrences(of: task.start, with: "START")
        .replacingOccurrences(of: task.end, with: "END")
    }
    for input in ["查询当前发布版本", "请回传文本 $(echo demo)", "整理笔记并返回摘要", "--help"] {
      let other = try ContextRequest(question: input)
      precondition(other.prompt.hasPrefix(input + "\n\n"))
      precondition(instructions(other) == instructions(request))
    }
    precondition(prompt.contains(request.start) && prompt.contains(request.end))
    precondition(request.response(from: prompt) == nil)
    precondition(request.response(from: "别的剪贴板内容") == nil)

    let evidence = "环境 Demo\n实例 demo-01，版本 42"
    let response = "\(request.start)\n\(evidence)\n\(request.end)"
    precondition(request.response(from: response) == evidence)
    precondition(
      request.response(from: response.replacingOccurrences(of: "\n", with: "\r\n")) == evidence)
    precondition(request.response(from: "\(request.start)\n\(evidence)") == nil)
    precondition(request.response(from: "\(request.start)\n \n\(request.end)") == nil)
    precondition(request.response(from: "其他内容\n" + response) == nil)
    precondition(request.response(from: response + "\n其他内容") == nil)
    let next = try ContextRequest(question: request.question)
    precondition(next.response(from: response) == nil)

    for invalid in ["  ", "a\u{0}b", String(repeating: "a", count: 8193)] {
      precondition((try? ContextRequest(question: invalid)) == nil)
    }
    let prefix = "中文🙂"
    let boundary =
      prefix + String(repeating: "a", count: request.availableBytes - prefix.utf8.count)
    let largest = try ContextRequest(question: boundary)
    precondition(largest.prompt.utf8.count == 8192)
    precondition(largest.scheduled(at: Date()).prompt.utf8.count == 8192)
    for extra in ["a", "字", "🙂"] {
      do {
        _ = try ContextRequest(question: boundary + extra)
        preconditionFailure("不得截断超长请求")
      } catch ContextRequest.Failure.tooLong(let actual, let available) {
        precondition(actual == 8192 + extra.utf8.count && available == boundary.utf8.count)
      }
    }
    precondition(request.response(from: "\(request.start)\n\u{1b}[2J\n\(request.end)") == nil)
    precondition(request.response(from: response + "\n" + response) == nil)
    print("通过：通用诉求保真、输入校验、回传匹配、错单和残缺回传过滤")
    try checkOptions()
    try await checkClipboard(request, response, evidence)
    try await checkSubmission()
    try await QueueTests.run()
    try await QueueProcesses.run()
  }

  static func checkOptions() throws {
    let defaults = try Options(["自定义任务"])
    precondition(!defaults.manual && defaults.timeout == 120 && defaults.question == "自定义任务")
    let literal = try Options(["--preview", "--", "--doctor"])
    precondition(literal.mode == .preview && literal.question == "--doctor")
    let options = try Options(["--manual", "--timeout", "25", "服务 A", "的状态"])
    precondition(options.manual && options.timeout == 25 && options.question == "服务 A 的状态")
    let preview = try Options(["--preview", "测试"])
    precondition(preview.mode == .preview)
    let timed = try Options(["--queue-timeout", "4", "--timeout", "3", "任务"])
    precondition(timed.queueTimeout == 4 && timed.timeout == 3 && defaults.queueTimeout == 600)
    precondition(defaults.reportBy == 90 && timed.reportBy == 2)
    let longer = try Options(["--report-by", "180", "跨页面核查"])
    precondition(longer.reportBy == 180 && longer.timeout == 210)
    let staged = try Options(["--report-by", "45", "--timeout", "80", "取证"])
    let request = try ContextRequest(question: staged.question, reportBy: staged.reportBy)
    let onDesktop = request.scheduled(at: Date(timeIntervalSince1970: 0))
    precondition(onDesktop.id == request.id && onDesktop.prompt.contains("45 秒"))
    precondition(
      onDesktop.prompt != request.prompt && onDesktop.prompt.utf8.count == request.prompt.utf8.count
    )
    let partial = "【阶段回传】已确认版本 A；待核实时间"
    precondition(
      onDesktop.response(from: "\(request.start)\n\(partial)\n\(request.end)") == partial)
    let id = UUID()
    let cancel = try Options(["--cancel", id.uuidString])
    let resume = try Options(["--resume", id.uuidString])
    precondition(cancel.mode == .cancel(id) && resume.mode == .resume(id))
    for invalid in [
      [], ["--preview"], ["--manual"], ["--"], ["--wrong"], ["--timeout"], ["--timeout", "0"],
      ["--timeout", "-1"],
      ["--timeout", "abc"], ["--timeout", "3601"], ["--doctor", "任务"],
      ["--open", "--preview"], ["--timeout", "9999999999999999999999999999"],
      ["--queue-timeout", "0", "不应执行"], ["--queue", "任务"], ["--cancel"], ["--resume", "x"],
      ["--report-by", "45", "--timeout", "45", "任务"], ["--report-by", "0", "任务"],
      ["--timeout", "10", "--report-by", "11", "任务"], ["--report-by", "3600", "任务"],
    ] {
      precondition((try? Options(invalid)) == nil)
    }
    print("通过：命令行参数、超时边界、预览模式与互斥选项")
  }

  @MainActor
  static func checkClipboard(_ request: ContextRequest, _ response: String, _ evidence: String)
    async throws
  {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString(response, forType: .string)
    var inbox = ReplyClipboard(board)
    precondition(inbox.read(request) == nil)
    try inbox.copyPrompt(request)
    precondition(board.string(forType: .string) == request.prompt && inbox.read(request) == nil)
    board.clearContents()
    board.setString("无关内容", forType: .string)
    precondition(inbox.read(request) == nil)
    board.clearContents()
    board.setString(response, forType: .string)
    let received = try await inbox.wait(for: request, timeout: .seconds(1))
    precondition(received == evidence && inbox.read(request) == nil)
    do {
      _ = try await inbox.wait(for: request, timeout: .zero)
      preconditionFailure("等待已超时")
    } catch ReplyClipboard.Failure.timeout {}
    print("通过：独立 macOS 剪贴板的提示词写入、旧内容忽略、有效结果只接收一次")
  }

  @MainActor
  static func checkSubmission() async throws {
    var field: String? = "已有草稿"
    var sent = 0
    var replacement: String?
    var accepted = false
    let composer = Composer(
      read: { field },
      fill: { field = replacement ?? $0 },
      send: {
        sent += 1
        if accepted { field = "" }
        return true
      }
    )
    let draft = try await composer.submit("测试")
    precondition(draft == .manual && field == "已有草稿" && sent == 0)
    field = nil
    let lost = try await composer.submit("测试")
    precondition(lost == .manual && field == nil && sent == 0)
    field = ""
    replacement = "内容变化"
    let changed = try await composer.submit("测试")
    precondition(changed == .review && sent == 0)
    field = ""
    replacement = nil
    let stuck = try await composer.submit("测试")
    precondition(stuck == .unconfirmed && sent == 1)
    field = ""
    accepted = true
    let posted = try await composer.submit("测试")
    precondition(posted == .posted && sent == 2)
    print("通过：保护草稿、失焦不提交、内容变化不提交、正确内容只提交一次")
  }
}
