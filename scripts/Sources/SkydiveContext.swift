import Foundation

@main
enum SkydiveContext {
  @MainActor
  static func main() async {
    do {
      let options = try Options(Array(CommandLine.arguments.dropFirst()))
      switch options.mode {
      case .help: print(Options.help)
      case .doctor:
        if let host = Skydive.host {
          print("ChatGPT 内置 Skydive    \(host.path)")
        } else {
          print("未找到含 Skydive 的 ChatGPT 桌面版。请安装或更新应用并完成首次设置。")
        }
        print("调用方辅助功能权限    \(Skydive.canSubmit ? "已授权" : "未授权，将转为手动粘贴")")
        print("请在 ChatGPT 中确认已登录并完成 Skydive 屏幕录制和控制权限设置。此检查不读取账户或授权记录。")
      case .requestAccess:
        if Skydive.canSubmit {
          print("当前调用方已获得辅助功能权限。")
        } else {
          Skydive.requestAccess()
          print(
            "在系统设置 → 隐私与安全性 → 辅助功能中允许调用方。从 ChatGPT 内调用时请检查 ChatGPT，从终端调用时请检查终端应用。只开启 Skydive 可能仍无法自动提交。请从相同入口运行 skydivectx --doctor 复查。"
          )
        }
      case .queue: try showQueue()
      case .cancel(let id):
        guard try TaskQueue.shared().cancel(id) else { throw TaskQueue.Failure.changed }
        print("已取消排队任务 \(id)")
      case .resume(let id):
        guard try TaskQueue.shared().resume(id) else { throw TaskQueue.Failure.changed }
        print("已解除暂停，未重试原任务 \(id)")
      case .open: try await run(options, request: nil)
      case .preview, .collect:
        let request = try ContextRequest(question: options.question, reportBy: options.reportBy)
        status(request.sizeSummary)
        if options.mode == .preview {
          print(request.prompt, terminator: isatty(STDOUT_FILENO) == 1 ? "\n" : "")
        } else {
          try await run(options, request: request)
        }
      }
    } catch TaskQueue.Failure.timedOut {
      status("排队超时，已移出队列。本次未操作 Skydive。")
      exit(75)
    } catch TaskQueue.Failure.cancelled {
      status("本次排队已取消，未操作 Skydive。")
      exit(130)
    } catch TaskQueue.Failure.changed {
      status("指定 ID 不存在或状态不允许操作，请运行 skydivectx --queue 核对。")
      exit(1)
    } catch TaskQueue.Failure.invalidOwner, TaskQueue.Failure.invalidRow {
      status("无法确认队列记录或任务归属，已停止操作。请检查 skydivectx --queue。")
      exit(1)
    } catch Options.Failure.usage {
      status(Options.help)
      exit(2)
    } catch ContextRequest.Failure.invalidQuestion {
      status("诉求不能为空或包含空字符。")
      exit(2)
    } catch ContextRequest.Failure.tooLong(let actual, let available) {
      let limit = ContextRequest.byteLimit
      status(
        "Skydive 完整提示词 \(actual)/\(limit) 字节（UTF-8），含时限和回传标记。正文最多 \(available) 字节，请至少缩减 \(actual-limit) 字节或拆分任务。未提交。"
      )
      exit(2)
    } catch ReplyClipboard.Failure.timeout {
      status("未在时限内收到本次标记的完整回传。请检查 Skydive，停止等待不会取消它正在执行的任务。")
      exit(124)
    } catch ReplyClipboard.Failure.copyFailed {
      status("写入剪贴板失败，请用 --preview 查看提示词。")
      exit(1)
    } catch Skydive.Failure.unavailable {
      status("未找到含 Skydive 的 ChatGPT 桌面版。")
      exit(1)
    } catch {
      status("调用失败。\(error.localizedDescription)")
      exit(1)
    }
  }

  @MainActor
  private static func showQueue() throws {
    let entries = try TaskQueue.shared().list()
    if entries.isEmpty { print("队列为空") }
    for (index, entry) in entries.enumerated() {
      print("#\(entry.sequence) \(entry.id) \(entry.state.rawValue) PID=\(entry.pid) 前方=\(index)")
      if entry.state == .paused { print(TaskQueue.recoveryMessage(entry.id)) }
    }
  }

  @MainActor
  private static func run(_ options: Options, request: ContextRequest?) async throws {
    let queue = try TaskQueue.shared()
    let id = request?.id ?? UUID()
    try await queue.acquire(id, timeout: .seconds(options.queueTimeout), report: status)
    var inbox = ReplyClipboard()
    let prepared: ContextRequest?
    do {
      try await Skydive.open()
      prepared = request?.scheduled(at: Date())
      if let prepared { try inbox.copyPrompt(prepared) }
    } catch {
      // No prompt was made available for submission.
      try queue.finish(id)
      throw error
    }
    guard let request = prepared else {
      try queue.finish(id)
      status("已向 ChatGPT 发送唤起 Skydive 的请求。")
      return
    }
    let result: String
    do {
      try await submit(request, options: options)
      result = try await inbox.wait(for: request, timeout: .seconds(options.timeout))
    } catch {
      try queue.pause(id)
      status(TaskQueue.recoveryMessage(id))
      throw error
    }
    try queue.finish(id)
    status(result.hasPrefix("【阶段回传】") ? "收到阶段回传 \(id)，请按缺口推进下一轮。" : "收到回传 \(id)")
    print(result)
  }

  @MainActor
  private static func submit(_ request: ContextRequest, options: Options) async throws {
    let submission = options.manual ? .manual : try await Skydive.submit(request.prompt)
    switch submission {
    case .manual:
      status("提示词已复制。请在 Skydive 的空输入框按 ⌘V，再按回车。")
    case .review:
      status("填入后焦点或内容未确认，没有按回车。请核对 Skydive 草稿，必要时重新粘贴并提交。")
    case .unconfirmed:
      status("已发送回车，但草稿仍在。请核对 Skydive 是否已开始执行，工具不会重复提交。")
    case .posted:
      status("已向 Skydive 输入框发送回车，请留意是否开始执行。")
    }
    status(
      "等待 \(request.start) 回传，目标 \(request.deadline) 前（\(request.reportBy) 秒），最多等待 \(options.timeout) 秒。Ctrl+C 仅停止等待。"
    )
  }

  private static func status(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
  }
}
