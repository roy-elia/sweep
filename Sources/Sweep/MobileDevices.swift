import Foundation
import SweepCore

/// iPhones and iPads this Mac is paired with (USB or Wi-Fi), with their battery charge, as the menu lists
/// them under Connected Devices. Read through Apple's MobileDevice framework (the one Finder syncs with): a device
/// is listed once it is seen and answers; the first connection to a device on Wi-Fi often fails, so it is retried.
@MainActor @Observable
final class MobileDevices {
  static let shared = MobileDevices()

  struct Phone: Equatable { let name: String; let percent: Int; let charging: Bool; let kind: String }
  private(set) var phones: [String: Phone] = [:]

  private typealias Callback = @convention(c) (UnsafePointer<UnsafeMutableRawPointer>?, UnsafeMutableRawPointer?) -> Void
  private typealias Subscribe = @convention(c) (Callback, UInt32, UInt32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32
  private typealias DevFn = @convention(c) (UnsafeMutableRawPointer) -> Int32
  private typealias CopyValue = @convention(c) (UnsafeMutableRawPointer, CFString?, CFString?) -> Unmanaged<AnyObject>?
  private typealias CopyID = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFString>?

  nonisolated(unsafe) private static let lib = dlopen("/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice", RTLD_NOW)
  private nonisolated static func fn<T>(_ name: String) -> T? { lib.flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: T.self) } }

  /// Devices seen so far, retained, by identifier.
  nonisolated(unsafe) private static var devices: [String: UnsafeMutableRawPointer] = [:]
  private static let lock = NSLock()
  private var subscribed = false
  private var timer: Timer?

  /// Starts listening for devices and reads their batteries every minute.
  func start() {
    guard !subscribed, let subscribe: Subscribe = Self.fn("AMDeviceNotificationSubscribe") else { return }
    subscribed = true
    var note: UnsafeMutableRawPointer?
    let cb: Callback = { info, _ in
      guard let info, let copyID: CopyID = MobileDevices.fn("AMDeviceCopyDeviceIdentifier") else { return }
      let dev = info.pointee
      let msg = UnsafeRawPointer(info).advanced(by: MemoryLayout<UnsafeMutableRawPointer>.size).load(as: UInt32.self)
      guard let id = copyID(dev)?.takeRetainedValue() as String? else { return }
      MobileDevices.lock.lock()
      if msg == 1 {
        if MobileDevices.devices[id] == nil { _ = Unmanaged<AnyObject>.fromOpaque(dev).retain(); MobileDevices.devices[id] = dev }
      } else if msg == 2, let old = MobileDevices.devices.removeValue(forKey: id) {
        Unmanaged<AnyObject>.fromOpaque(old).release()
      }
      MobileDevices.lock.unlock()
      Task { @MainActor in
        if msg == 2 { MobileDevices.shared.phones[id] = nil } else { MobileDevices.shared.refresh() }
      }
    }
    _ = subscribe(cb, 0, 0, nil, &note)
    timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in Task { @MainActor in MobileDevices.shared.refresh() } }
  }

  private var reading = false

  /// Reads each known device's name and battery off the main thread.
  func refresh() {
    guard !reading else { return }
    reading = true
    Self.lock.lock(); let snapshot = Self.devices; Self.lock.unlock()
    Task.detached(priority: .utility) {
      var found: [String: Phone] = [:]
      for (id, dev) in snapshot { if let p = Self.read(dev) { found[id] = p } }
      let readings = found
      await MainActor.run {
        // A device that did not answer this time keeps its last reading until it disconnects.
        for (id, p) in readings { MobileDevices.shared.phones[id] = p }
        MobileDevices.shared.reading = false
      }
    }
  }

  nonisolated private static func read(_ dev: UnsafeMutableRawPointer) -> Phone? {
    guard let connect: DevFn = fn("AMDeviceConnect"), let validate: DevFn = fn("AMDeviceValidatePairing"),
          let start: DevFn = fn("AMDeviceStartSession"), let stop: DevFn = fn("AMDeviceStopSession"),
          let disconnect: DevFn = fn("AMDeviceDisconnect"), let copy: CopyValue = fn("AMDeviceCopyValue") else { return nil }
    var ok = false
    for _ in 0..<5 { if connect(dev) == 0 { ok = true; break }; Thread.sleep(forTimeInterval: 0.5) }
    guard ok else { return nil }
    defer { _ = disconnect(dev) }
    guard validate(dev) == 0, start(dev) == 0 else { return nil }
    defer { _ = stop(dev) }
    let name = copy(dev, nil, "DeviceName" as CFString)?.takeRetainedValue() as? String
    let kind = copy(dev, nil, "DeviceClass" as CFString)?.takeRetainedValue() as? String ?? "iPhone"
    let pct = copy(dev, "com.apple.mobile.battery" as CFString, "BatteryCurrentCapacity" as CFString)?.takeRetainedValue() as? Int
    let charging = copy(dev, "com.apple.mobile.battery" as CFString, "BatteryIsCharging" as CFString)?.takeRetainedValue() as? Bool ?? false
    guard let name, let pct else { return nil }
    return Phone(name: name, percent: pct, charging: charging, kind: kind)
  }
}
