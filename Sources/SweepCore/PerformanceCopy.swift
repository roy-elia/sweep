import Foundation

/// The wording for the Performance tools' results.
public enum PerformanceCopy {
  public enum Tool: Sendable { case runTasks, loginItems, backgroundItems }
  public enum TaskFailure: Equatable, Sendable { case unknown, timedOut, notAuthorized, cancelled }

  /// The finished tile's title: "3 Maintenance Tasks Completed", "1 Login Item Removed".
  public static func done(_ tool: Tool, count: Int) -> String {
    let n = max(count, 1)
    switch tool {
    case .runTasks: return "\(n) Maintenance \(n == 1 ? "Task" : "Tasks") Completed"
    case .loginItems: return "\(n) Login \(n == 1 ? "Item" : "Items") Removed"
    case .backgroundItems: return "\(n) Background \(n == 1 ? "Item" : "Items") Removed"
    }
  }

  /// The finished tile's line under the title.
  public static func doneDescription(_ tool: Tool) -> String {
    switch tool {
    case .runTasks: "Maintenance finished."
    case .loginItems: "Less will launch at your next login."
    case .backgroundItems: "Your Mac has fewer background items to run."
    }
  }

  /// The failed tile's line.
  public static func failure(_ tool: Tool) -> String {
    switch tool {
    case .runTasks: "Some tasks did not run. Try again."
    case .loginItems: "Some login items are still there. Try again."
    case .backgroundItems: "Some background items are still there. Quit their apps and try again."
    }
  }

  /// One task's error sentence.
  public static func taskError(_ task: MaintenanceTask, _ failure: TaskFailure) -> String {
    let name = "\"\(task.title)\""
    switch failure {
    case .unknown: return "\(name) failed to run, and macOS gave no reason."
    case .timedOut: return "\(name) took too long and was stopped."
    case .notAuthorized: return "\(name) needs your administrator approval, which was not given."
    case .cancelled: return "\(name) was cancelled before it finished."
    }
  }

  /// What a tool's or the administrator prompt's error text means.
  public static func failure(fromToolError text: String) -> TaskFailure {
    let t = text.lowercased()
    if t.contains("timed out") || t.contains("timeout") { return .timedOut }
    // The administrator prompt's Cancel ("User canceled. (-128)", or Sweep's own "Cancelled.").
    if t.contains("-128") || t.contains("cancel") || t.contains("not authorized") { return .notAuthorized }
    return .unknown
  }
}
