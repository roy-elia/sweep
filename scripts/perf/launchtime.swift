import AppKit
// usage: launchtime <app path> ; quits running copies, launches, prints ms until first normal window is on screen, then pid
let path = CommandLine.arguments[1]
let url = URL(fileURLWithPath: path)
let bid = Bundle(url: url)!.bundleIdentifier!
for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) { app.terminate() }
var waited = 0
while !NSRunningApplication.runningApplications(withBundleIdentifier: bid).isEmpty && waited < 200 { usleep(50_000); waited += 1 }
for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) { app.forceTerminate() }
usleep(1_500_000)
let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
let t0 = Date()
var pid: pid_t = 0
let sem = DispatchSemaphore(value: 0)
NSWorkspace.shared.openApplication(at: url, configuration: cfg) { app, err in pid = app?.processIdentifier ?? 0; if let err { print("error", err) }; sem.signal() }
while sem.wait(timeout: .now() + 0.005) == .timedOut { RunLoop.current.run(until: Date() + 0.005) }
while Date().timeIntervalSince(t0) < 30 {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
  if list.contains(where: { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
      && ((($0[kCGWindowBounds as String] as? [String: CGFloat])?["Width"]) ?? 0) > 400 }) {
    print(Int(Date().timeIntervalSince(t0) * 1000), pid); exit(0)
  }
  usleep(5_000)
}
print("timeout", pid)
