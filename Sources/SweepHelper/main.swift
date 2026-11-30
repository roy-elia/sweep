import Foundation
import SweepCore

/// Sweep's privileged helper. launchd starts it on demand as root; it answers one question
/// ("how big are these system cache and log folders?") and only for Sweep itself.
final class Service: NSObject, SweepHelperProtocol {
  /// The connected Sweep's user: files go to that user's Trash, tasks run on that user's behalf.
  let uid: uid_t
  init(uid: uid_t) { self.uid = uid }

  func measure(_ paths: [String], reply: @escaping ([String: NSNumber]) -> Void) {
    reply(SweepHelper.measure(paths).mapValues { NSNumber(value: $0) })
  }

  func update(_ path: String, reply: @escaping (String?) -> Void) {
    let error = SweepHelper.replaceHelper(from: path)
    reply(error)
    // Quit once the reply is out; launchd starts the new binary on the next message.
    if error == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) } }
  }

  func perform(_ ops: Data, reply: @escaping (String?) -> Void) {
    guard let list = try? JSONDecoder().decode([RootOp].self, from: ops) else { reply("Unreadable request."); return }
    reply(SweepHelper.perform(list, uid: uid))
  }
}

final class Delegate: NSObject, NSXPCListenerDelegate {
  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
    // The system checks the caller's code signature on every message.
    c.setCodeSigningRequirement(SweepHelper.clientRequirement)
    c.exportedInterface = NSXPCInterface(with: SweepHelperProtocol.self)
    c.exportedObject = Service(uid: c.effectiveUserIdentifier)
    c.resume()
    return true
  }
}

if CommandLine.arguments.contains("--version") { print(SweepHelper.version); exit(0) }

let delegate = Delegate()
let listener = NSXPCListener(machServiceName: SweepHelper.label)
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
