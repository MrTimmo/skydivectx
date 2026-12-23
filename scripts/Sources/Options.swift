import Foundation

struct Options {
  enum Mode: Equatable {
    case collect, preview, doctor, open, requestAccess, help, queue
    case cancel(UUID)
    case resume(UUID)
  }
  enum Failure: Error { case usage }

  static let help = """
    用法  skydivectx "自定义诉求"
          skydivectx [--manual] [--queue-timeout 秒数] [--report-by 秒数] [--timeout 秒数] [--] "自定义诉求"
          skydivectx --preview [--] "自定义诉求"
          skydivectx --doctor | --request-access | --open
          skydivectx --queue | --cancel 任务ID | --resume 任务ID

    唤起 Skydive，尝试自动提交诉求，等待剪贴板回传并打印结果。
    Skydive 单次提示词上限为 8192 字节（UTF-8），包含自动追加的时限和回传标记。超长时请分轮。
    任务内容由调用方指定，工具会覆盖系统剪贴板。以短横线开头的诉求请放在 -- 后。
    缺权限或无法定位空输入框时会复制提示词，请在 Skydive 中按 ⌘V 和回车。
    --manual          始终手动粘贴提交
    --queue-timeout 秒数  最长排队 1 到 86400 秒，默认 600 秒
    --report-by 秒数  要求在该时间内交付结果或阶段结论，默认 90 秒，应早于 --timeout
    --timeout 秒数    最长等待回传 1 到 3600 秒，默认 120 秒，排队不计入
    --queue           查看本机当前用户的任务顺序和状态
    --cancel 任务ID    只取消尚未执行的指定任务
    --resume 任务ID    确认旧任务已停止后，解除该任务造成的暂停，不重试
    --preview         预览完整提示词和字节用量，HH:mm:ss 在实际执行时填入
    --doctor          检查应用和辅助功能权限
    --request-access  发起 macOS 辅助功能授权请求
    --open            只唤起 Skydive
    """

  private(set) var mode = Mode.collect
  private(set) var manual = false
  private(set) var timeout = 120
  private(set) var reportBy = 90
  private(set) var queueTimeout = 600
  let question: String

  init(_ args: [String]) throws {
    if args.first == "--cancel" || args.first == "--resume" {
      guard args.count == 2, let id = UUID(uuidString: args[1]) else { throw Failure.usage }
      mode = args[0] == "--cancel" ? .cancel(id) : .resume(id)
      question = ""
      return
    }
    if let flag = args.first,
      let action = [
        "--doctor": Mode.doctor, "--open": .open, "--request-access": .requestAccess,
        "--help": .help, "-h": .help, "--queue": .queue,
      ][flag]
    {
      guard args.count == 1 else { throw Failure.usage }
      mode = action
      question = ""
      return
    }
    var words: [String] = []
    var requestedReport: Int?
    var explicitTimeout = false
    var arguments = args.makeIterator()
    while let word = arguments.next() {
      if word == "--" {
        while let literal = arguments.next() { words.append(literal) }
        break
      }
      switch word {
      case "--preview": mode = .preview
      case "--manual": manual = true
      case "--report-by", "--timeout", "--queue-timeout":
        let limit = word == "--queue-timeout" ? 86400 : 3600
        guard let value = arguments.next(), let seconds = Int(value), (1...limit).contains(seconds)
        else { throw Failure.usage }
        if word == "--timeout" {
          explicitTimeout = true
          timeout = seconds
        } else if word == "--report-by" {
          requestedReport = seconds
        } else {
          queueTimeout = seconds
        }
      default:
        guard !word.hasPrefix("-") else { throw Failure.usage }
        words.append(word)
      }
    }
    guard !words.isEmpty else { throw Failure.usage }
    if let requestedReport {
      if !explicitTimeout { timeout = max(timeout, min(3600, requestedReport + 30)) }
      guard requestedReport < timeout else { throw Failure.usage }
      reportBy = requestedReport
    } else {
      reportBy = max(1, timeout * 3 / 4)
    }
    question = words.joined(separator: " ")
  }
}
