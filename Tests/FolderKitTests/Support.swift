import AppKit
@testable import FolderKit
import Testing

// Suites nest in this one so tests run one at a time: they share the file
// queue, the thumbnail cache and the pasteboard.
@Suite(.serialized) struct FolderKitTests {}

func waitUntil(_ description: String, timeout: Duration = .seconds(10), sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now + timeout

  while !condition() {
    try #require(ContinuousClock.now < deadline, "Timed out: \(description)", sourceLocation: sourceLocation)
    try await Task.sleep(for: .milliseconds(10))
  }
}

final class TestDrag: NSObject, NSDraggingInfo {
  var draggingDestinationWindow: NSWindow? { nil }
  var draggingSourceOperationMask: NSDragOperation = [.copy, .move, .link]
  var draggingLocation: NSPoint = .zero
  var draggedImageLocation: NSPoint { .zero }
  nonisolated var draggedImage: NSImage? { nil }
  let draggingPasteboard = NSPasteboard.withUniqueName()
  var draggingSource: Any?
  var draggingSequenceNumber = 1
  var draggingFormation: NSDraggingFormation = .default
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }
  func resetSpringLoading() {}
  func slideDraggedImage(to screenPoint: NSPoint) {}
  nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
  func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

/// A small disk image mounted inside a test's own folder, so what a test
/// moves to the Trash lands in this volume's Trash, never the user's.
/// Callers detach it when done.
struct TemporaryVolume {
  let url: URL

  init(in folder: URL, megabytes: Int = 16) throws {
    url = folder.appendingPathComponent("volume")
    let image = folder.appendingPathComponent("volume.dmg")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try Self.hdiutil(["create", "-quiet", "-size", "\(megabytes)m", "-fs", "APFS", "-volname", "FolderKitTests", image.path])
    try Self.hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", url.path, image.path])
  }

  func detach() { try? Self.hdiutil(["detach", "-quiet", "-force", url.path]) }

  static func hdiutil(_ arguments: [String]) throws {
    let process = try Process.run(URL(fileURLWithPath: "/usr/bin/hdiutil"), arguments: arguments)
    process.waitUntilExit()
    try #require(process.terminationStatus == 0, "hdiutil \(arguments.joined(separator: " ")) failed")
  }
}

/// Runs `body` on the file queue, as the app's file actions do, and waits for it.
func onFileQueue<Value: Sendable>(_ body: @escaping @Sendable () throws -> Value) async throws -> Value {
  try await withCheckedThrowingContinuation { continuation in
    FileOperations.run(body) { continuation.resume(with: $0) }
  }
}
