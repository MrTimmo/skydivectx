import AppKit
import ApplicationServices

@MainActor
enum Skydive {
  enum Failure: Error { case unavailable }

  static var host: URL? {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex"),
      Bundle(url: url.appending(path: "Contents/Resources/Skydive.app"))?.bundleIdentifier
        == "com.openai.sky.dive"
    else { return nil }
    return url
  }

  static var canSubmit: Bool { AXIsProcessTrusted() && CGPreflightPostEventAccess() }

  static func requestAccess() {
    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)
  }

  static func open() async throws {
    guard let host, let link = URL(string: "codex://skydive") else { throw Failure.unavailable }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    config.addsToRecentItems = false
    _ = try await NSWorkspace.shared.open([link], withApplicationAt: host, configuration: config)
  }

  static func submit(_ prompt: String) async throws -> Composer.Submission {
    guard canSubmit else { return .manual }
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
      if let composer = try await activateComposer() { return try await composer.submit(prompt) }
      try await Task.sleep(for: .milliseconds(100))
    }
    return .manual
  }

  private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else {
      return nil
    }
    return result
  }

  private static func element(_ name: String, of root: AXUIElement) -> AXUIElement? {
    guard let value = attribute(name, of: root), CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return (value as! AXUIElement)
  }

  private static func editors(in node: AXUIElement, depth: Int = 0) -> [AXUIElement] {
    if attribute(kAXRoleAttribute, of: node) as? String == kAXTextAreaRole { return [node] }
    guard depth < 8, let children = attribute(kAXChildrenAttribute, of: node) as? [AXUIElement]
    else { return [] }
    return children.flatMap { editors(in: $0, depth: depth + 1) }
  }

  // Skydive's panel can report a focused editor while the app still ignores keyboard events.
  private static func activateComposer() async throws -> Composer? {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.sky.dive")
    guard apps.count == 1, let app = apps.first, !app.isHidden else { return nil }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    guard let window = element(kAXFocusedWindowAttribute, of: root) else { return nil }
    let fields = editors(in: window)
    var pid: pid_t = 0
    guard fields.count == 1, let field = fields.first,
      AXUIElementGetPid(field, &pid) == .success, pid == app.processIdentifier
    else { return nil }
    if !app.isActive { _ = app.activate(options: []) }
    _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    try await Task.sleep(for: .milliseconds(300))

    func focused() -> Bool {
      guard !app.isTerminated, app.isActive,
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
        let current = element(kAXFocusedUIElementAttribute, of: root),
        let owner = element(kAXFocusedWindowAttribute, of: root)
      else { return false }
      return CFEqual(owner, window) && CFEqual(current, field)
        && attribute(kAXFocusedAttribute, of: field) as? Bool == true
    }
    return Composer(
      read: { focused() ? attribute(kAXValueAttribute, of: field) as? String : nil },
      fill: { prompt in
        guard focused(), attribute(kAXValueAttribute, of: field) as? String == "",
          NSPasteboard.general.string(forType: .string) == prompt
        else { return }
        _ = try await key(9, flags: .maskCommand, to: pid)
      },
      send: {
        guard focused() else { return false }
        return try await key(36, flags: [], to: pid)
      }
    )
  }

  private static func key(_ code: CGKeyCode, flags: CGEventFlags, to pid: pid_t) async throws
    -> Bool
  {
    let source = CGEventSource(stateID: .combinedSessionState)
    guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
      let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
    else { return false }
    down.flags = flags
    up.flags = flags
    down.postToPid(pid)
    defer { up.postToPid(pid) }
    try await Task.sleep(for: .milliseconds(35))
    return true
  }
}
