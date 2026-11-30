import Foundation

/// Where AI apps and tools keep caches, logs and temporary files. Conversation history is never listed.
struct AIClutterSource: Sendable {
  let tool: String
  /// Relative to home. `tmp:` means relative to the temporary folder. A trailing `*` in the last
  /// component matches by prefix or suffix (`codex-browser-use*`, `*.log`).
  let path: String
  let kind: String
}

enum AIClutterCatalog {
  static let caches = "Caches", logs = "Logs", temp = "Temp Files", stale = "Stale Versions"

  /// The cache folders every Electron app keeps under Application Support.
  static let electronFolders = ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnWebGPUCache", "GraphiteDawnCache", "Service Worker/CacheStorage"]

  static func electron(_ tool: String, _ name: String, extra: [String] = []) -> [AIClutterSource] {
    (electronFolders + extra).map { AIClutterSource(tool: tool, path: "Library/Application Support/\(name)/\($0)", kind: caches) }
  }

  /// Chromium profile caches, for the browser profiles Antigravity and the DevTools MCP server create.
  static func profile(_ tool: String, _ root: String, defaults: [String]) -> [AIClutterSource] {
    (defaults.map { "Default/\($0)" } + ["GraphiteDawnCache", "component_crx_cache", "extensions_crx_cache"])
      .map { AIClutterSource(tool: tool, path: "\(root)/\($0)", kind: caches) }
  }

  static let sources: [AIClutterSource] = {
    var s: [AIClutterSource] = []
    func add(_ tool: String, _ path: String, _ kind: String) { s.append(AIClutterSource(tool: tool, path: path, kind: kind)) }
    // Claude desktop
    add("Claude", "Library/Caches/com.anthropic.claudefordesktop", caches)
    add("Claude", "Library/Caches/com.anthropic.claudefordesktop.ShipIt", caches)
    s += electron("Claude", "Claude", extra: ["GPUPersistentCache", "DawnGraphiteCache"])
    add("Claude", "Library/Application Support/Claude/Crashpad", logs)
    add("Claude", "Library/Logs/Claude", logs)
    // Claude Code
    add("Claude Code", "Library/Caches/claude-cli-nodejs", caches)
    add("Claude Code", ".claude/shell-snapshots", temp)
    add("Claude Code", ".claude/debug", logs)
    for p in [".claude/cache", ".claude/telemetry", ".claude/stats-cache.json", ".claude/mcp-needs-auth-cache.json", ".claude/plugins/install-counts-cache.json"] {
      add("Claude Code", p, caches)
    }
    // ChatGPT, Codex
    add("ChatGPT", "Library/Caches/com.openai.chat", caches)
    add("Codex", ".codex/log", logs)
    add("Codex", ".codex/tmp", caches)
    add("Codex", ".codex/cache/codex_apps_tools", caches)
    add("Codex", ".codex/cache/codex_apps_server_info", caches)
    for p in ["Library/Caches/com.openai.codex", "Library/Caches/com.openai.sky.CUAService", "Library/Caches/Codex"] { add("Codex", p, caches) }
    s += electron("Codex", "Codex")
    add("Codex", "tmp:codex-browser-use*", temp)
    // Cursor
    add("Cursor", "Library/Caches/com.todesktop.230313mzl4w4u92", caches)
    add("Cursor", "Library/Caches/com.todesktop.230313mzl4w4u92.ShipIt", caches)
    s += electron("Cursor", "Cursor", extra: ["CachedData"])
    add("Cursor", "Library/Application Support/Cursor/logs", logs)
    add("Cursor", ".local/share/cursor-agent/*.log", logs)
    // Gemini and Antigravity
    add("Gemini", ".gemini/tmp", caches)
    add("Antigravity", "Library/Caches/com.google.antigravity", caches)
    s += electron("Antigravity", "Antigravity")
    s += electron("Antigravity", "Antigravity IDE")
    s += profile("Antigravity", ".gemini/antigravity-browser-profile",
                 defaults: ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "Service Worker/CacheStorage"])
    // OpenCode
    add("OpenCode", ".local/share/opencode/log", logs)
    add("OpenCode", ".cache/opencode", caches)
    add("OpenCode", "tmp:opencode*", temp)
    // Chrome DevTools MCP
    s += profile("Chrome DevTools MCP", ".cache/chrome-devtools-mcp/chrome-profile",
                 defaults: ["Cache", "Code Cache", "GPUCache", "DawnCache", "GrShaderCache", "GraphiteDawnCache", "Service Worker/CacheStorage"])
    add("GitHub Copilot", "Library/Caches/github-copilot", caches)
    return s
  }()

  /// The folders and files a source names right now.
  static func resolve(_ s: AIClutterSource, home: URL, tmp: URL?) -> [URL] {
    var path = s.path
    var base = home
    if path.hasPrefix("tmp:") {
      guard let tmp else { return [] }
      base = tmp
      path.removeFirst(4)
    }
    let url = base.appending(path: path)
    let last = url.lastPathComponent
    guard last.contains("*") else { return FileManager.default.fileExists(atPath: url.path) ? [url] : [] }
    let parts = last.components(separatedBy: "*")
    let prefix = parts.first ?? "", suffix = parts.count > 1 ? parts.last! : ""
    return FileSizer.children(of: url.deletingLastPathComponent())
      .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.lastPathComponent.hasSuffix(suffix) && $0.lastPathComponent != ".DS_Store" }
  }

  /// Claude Code versions other than the one `~/.local/bin/claude` points at. Nothing is listed
  /// when the active version cannot be told.
  static func staleClaudeVersions(home: URL) -> [URL] {
    let link = home.appending(path: ".local/bin/claude")
    let active = link.resolvingSymlinksInPath().standardizedFileURL.path
    let versions = home.appending(path: ".local/share/claude/versions")
    guard FileManager.default.fileExists(atPath: link.path) else { return [] }
    return FileSizer.children(of: versions).filter { v in
      let p = v.resolvingSymlinksInPath().standardizedFileURL.path
      return p != active && !v.lastPathComponent.hasPrefix(".")
    }
  }
}
