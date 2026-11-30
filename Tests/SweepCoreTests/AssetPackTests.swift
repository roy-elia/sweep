import Foundation
import ImageIO
import Testing
@testable import SweepCore

private let soundSlots: Set<String> = ["scanStart", "scanDone", "cleanDone", "pressDown", "pressUp"]
private let moduleIDs: Set<String> = ["quickCheck", "cleanup", "protection"]

/// A pack folder with the given manifest JSON and empty placeholder files.
private func pack(_ manifest: String, files: [String] = []) throws -> URL {
  let root = FileManager.default.temporaryDirectory.appending(path: "sweep-pack-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  for f in files {
    let u = root.appending(path: f)
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([0]).write(to: u)
  }
  try manifest.data(using: .utf8)!.write(to: root.appending(path: "manifest.json"))
  return root
}

/// A real multi-frame GIF so frame counts can be checked.
private func writeGIF(frames: Int, to url: URL) throws {
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  let dst = try #require(CGImageDestinationCreateWithURL(url as CFURL, "com.compuserve.gif" as CFString, frames, nil))
  let ctx = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  for i in 0..<frames {
    ctx.setFillColor(CGColor(red: CGFloat(i) / CGFloat(frames), green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
    CGImageDestinationAddImage(dst, try #require(ctx.makeImage()), nil)
  }
  #expect(CGImageDestinationFinalize(dst))
}

@Test func assetPackLoadsAndResolvesSlots() throws {
  let root = try pack("""
  {"version": 1,
   "sounds": {"scanDone": "sounds/done.wav"},
   "modules": {"cleanup": {"emblem": "img/cleanup.png", "buttonFill": "img/fill.png",
                           "intro": {"file": "anim/intro.gif", "fps": 30, "restFrame": 1},
                           "scanLoop": {"file": "anim/loop.gif"}}}}
  """, files: ["sounds/done.wav", "img/cleanup.png", "img/fill.png"])
  try writeGIF(frames: 3, to: root.appending(path: "anim/intro.gif"))
  try writeGIF(frames: 2, to: root.appending(path: "anim/loop.gif"))

  let p = try AssetPack.load(from: root)
  #expect(p.validate(soundSlots: soundSlots, moduleIDs: moduleIDs).isEmpty)
  #expect(p.sound("scanDone")?.lastPathComponent == "done.wav")
  #expect(p.sound("scanStart") == nil)
  let m = try #require(p.module("cleanup"))
  #expect(p.url(m.emblem)?.lastPathComponent == "cleanup.png")
  #expect(m.intro?.fps == 30 && m.intro?.restFrame == 1)
  #expect(m.scanLoop?.fps == nil)  // the player picks its default
  #expect(p.module("protection") == nil)
}

@Test func assetPackWithoutManifestIsNotAPack() throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "sweep-empty-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  #expect(throws: (any Error).self) { try AssetPack.load(from: root) }
}

@Test func assetPackReportsEveryProblemInPlainWords() throws {
  let root = try pack("""
  {"version": 1,
   "sounds": {"scanDon": "sounds/done.wav", "pressUp": "sounds/up.txt", "pressDown": "../outside.wav"},
   "modules": {"cleanUp": {"emblem": "img/a.png"},
               "protection": {"emblme": "img/a.png", "buttonFill": "img/missing.png",
                              "intro": {"file": "anim/intro.gif", "fps": 0, "restFrame": 9}}}}
  """, files: ["sounds/done.wav", "sounds/up.txt", "img/a.png"])
  try writeGIF(frames: 3, to: root.appending(path: "anim/intro.gif"))

  let problems = try AssetPack.load(from: root).validate(soundSlots: soundSlots, moduleIDs: moduleIDs)
  let text = problems.joined(separator: "\n")
  #expect(text.contains("Unknown sound slot \"scanDon\""))
  #expect(text.contains("sounds.pressUp: \"sounds/up.txt\" is not an audio file"))
  #expect(text.contains("sounds.pressDown: \"../outside.wav\" points outside the pack folder"))
  #expect(text.contains("Unknown module \"cleanUp\""))
  #expect(text.contains("modules.protection: unknown key \"emblme\""))
  #expect(text.contains("modules.protection.buttonFill: \"img/missing.png\" does not exist"))
  #expect(text.contains("modules.protection.intro: fps must be between 1 and 120"))
  #expect(text.contains("modules.protection.intro: restFrame 9 is past the last frame (the file has 3)"))
}

@Test func assetPackRejectsWrongVersionAndAbsolutePaths() throws {
  let root = try pack("""
  {"version": 2, "sounds": {"scanDone": "/System/Library/Sounds/Glass.aiff"}}
  """)
  let text = try AssetPack.load(from: root).validate(soundSlots: soundSlots, moduleIDs: moduleIDs).joined(separator: "\n")
  #expect(text.contains("version must be 1"))
  #expect(text.contains("points outside the pack folder"))
  // Unsafe paths never resolve, even if validation is skipped.
  #expect(try AssetPack.load(from: root).sound("scanDone") == nil)
}

@Test func assetPackManifestIsBuiltFromFileNames() throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "sweep-build-\(UUID().uuidString)")
  for f in ["Sounds/scanDone.wav", "Sounds/pressUp.m4a", "Motion/cleanup.intro.heif", "Motion/cleanup.scanLoop.gif",
            "Icons/protection.emblem.png", "Icons/protection.buttonFill.png",
            "Icons/notes.txt", "Icons/cleanUp.emblem.png", "Sounds/scanDon.wav", ".DS_Store"] {
    let u = root.appending(path: f)
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([0]).write(to: u)
  }
  let result = AssetPack.buildManifest(in: root, soundSlots: soundSlots, moduleIDs: moduleIDs)
  let m = result.manifest
  #expect(m.version == 1)
  #expect(m.sounds == ["scanDone": "Sounds/scanDone.wav", "pressUp": "Sounds/pressUp.m4a"])
  #expect(m.modules?["cleanup"]?.intro == AssetPack.Sequence(file: "Motion/cleanup.intro.heif", fps: 30, restFrame: nil))
  #expect(m.modules?["cleanup"]?.scanLoop?.file == "Motion/cleanup.scanLoop.gif")
  #expect(m.modules?["protection"]?.emblem == "Icons/protection.emblem.png")
  #expect(m.modules?["protection"]?.buttonFill == "Icons/protection.buttonFill.png")
  // Files that match no slot are listed, not guessed.
  #expect(Set(result.unmatched) == ["Icons/notes.txt", "Icons/cleanUp.emblem.png", "Sounds/scanDon.wav"])

  // Written manifests load back and validate (empty placeholder files, so no frame checks fail).
  try AssetPack.write(m, to: root)
  #expect(try AssetPack.load(from: root).manifest.sounds?["scanDone"] == "Sounds/scanDone.wav")
}

@Test func assetPackIconsAreBuiltFromFileNamesAndValidated() throws {
  let iconIDs: Set<String> = ["systemJunk", "privacy.safari"]
  let root = FileManager.default.temporaryDirectory.appending(path: "sweep-icons-\(UUID().uuidString)")
  for f in ["icon.systemJunk.png", "Icons/icon.privacy.safari.png", "icon.nope.png", "icon.systemJunk.wav"] {
    let u = root.appending(path: f)
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([0]).write(to: u)
  }
  let result = AssetPack.buildManifest(in: root, soundSlots: soundSlots, moduleIDs: moduleIDs, iconIDs: iconIDs)
  #expect(result.manifest.icons == ["systemJunk": "icon.systemJunk.png", "privacy.safari": "Icons/icon.privacy.safari.png"])
  #expect(Set(result.unmatched) == ["icon.nope.png", "icon.systemJunk.wav"])

  try AssetPack.write(result.manifest, to: root)
  let p = try AssetPack.load(from: root)
  #expect(p.validate(soundSlots: soundSlots, moduleIDs: moduleIDs, iconIDs: iconIDs).isEmpty)
  #expect(p.icon("privacy.safari")?.lastPathComponent == "icon.privacy.safari.png")
  // An unknown id or a non-image is reported.
  let bad = try pack(#"{"version": 1, "icons": {"nope": "a.png", "systemJunk": "b.wav"}}"#, files: ["a.png", "b.wav"])
  let problems = try AssetPack.load(from: bad).validate(soundSlots: soundSlots, moduleIDs: moduleIDs, iconIDs: iconIDs)
  #expect(problems.contains { $0.contains("Unknown icon \"nope\"") })
  #expect(problems.contains { $0.contains("icons.systemJunk") && $0.contains("not an image") })
}
