import AppKit
@testable import FolderKit
import Testing

/// Drops that must stay safe when keys, files or volumes change under them.
extension FolderKitTests.DropTests {
  @Test func modifierChangesUpdateFeedbackAndRefuseStaleActions() async throws {
    var keys: NSEvent.ModifierFlags = []
    let modifierSource = from.appendingPathComponent("changing-keys.txt")
    try Data("preserve".utf8).write(to: modifierSource)
    let modifierDrag = TestDrag()
    #expect(modifierDrag.draggingPasteboard.writeObjects([modifierSource as NSURL]))
    let changingKeys = FileDropController(directoryURL: to, allowsDrops: true, showError: { error, _, _ in Issue.record("Unexpected error: \(error)") }, modifierFlags: { keys })
    try await waitUntil("drop callback", timeout: .seconds(5)) { changingKeys.validateDrop(modifierDrag, on: to) == .move }
    keys = .option
    #expect(!changingKeys.acceptDrop(modifierDrag, on: to), "A stale Move cursor must not execute Copy")
    #expect(changingKeys.validateDrop(modifierDrag, on: to) == .copy)
    keys = [.option, .command]
    #expect(changingKeys.validateDrop(modifierDrag, on: to) == .link)
    modifierDrag.draggingSourceOperationMask = .copy
    #expect(changingKeys.validateDrop(modifierDrag, on: to) == [])
    #expect(!changingKeys.acceptDrop(modifierDrag, on: to))
    keys = .option
    #expect(changingKeys.validateDrop(modifierDrag, on: to) == .copy)
    #expect(changingKeys.acceptDrop(modifierDrag, on: to))
    #expect(!changingKeys.acceptDrop(modifierDrag, on: to), "Never run an accepted drop twice")
    let copied = to.appendingPathComponent(modifierSource.lastPathComponent)
    try await waitUntil("copied file", timeout: .seconds(5)) { (try? Data(contentsOf: copied)) == Data("preserve".utf8) }
    #expect(fm.fileExists(atPath: modifierSource.path))
    modifierDrag.draggingPasteboard.releaseGlobally()
  }

  // Hold the file worker so the source can disappear after acceptance but before revalidation.
  @Test func vanishedSourceGetsItsOwnError() async throws {
    let vanished = from.appendingPathComponent("vanished.txt")
    try Data("source".utf8).write(to: vanished)
    let vanishedDrag = TestDrag()
    #expect(vanishedDrag.draggingPasteboard.writeObjects([vanished as NSURL]))
    var unavailableError: FileDropError?
    let missingSourceController = FileDropController(directoryURL: to, allowsDrops: true, showError: { error, _, _ in unavailableError = error as? FileDropError }, modifierFlags: { .option })
    try await waitUntil("drop callback", timeout: .seconds(5)) { missingSourceController.validateDrop(vanishedDrag, on: to) == .copy }
    let gate = DispatchSemaphore(value: 0)
    FileOperations.run({ #expect(gate.wait(timeout: .now() + 10) == .success) }) { _ in }
    #expect(missingSourceController.acceptDrop(vanishedDrag, on: to))
    try fm.removeItem(at: vanished)
    var mainQueueRan = false
    DispatchQueue.main.async { mainQueueRan = true; gate.signal() }
    try await waitUntil("drop callback", timeout: .seconds(5)) { unavailableError != nil }
    #expect(unavailableError == .sourceUnavailable && mainQueueRan)
    #expect(!fm.fileExists(atPath: to.appendingPathComponent(vanished.lastPathComponent).path))
    vanishedDrag.draggingPasteboard.releaseGlobally()
  }

  // A conflict prompt can outlive the destination, source, or existing file it describes.
  @Test(arguments: ["destination", "source", "existing"])
  func changesDuringAConflictCannotRedirectTheDrop(scenario: String) async throws {
    let batchRoot = root.appendingPathComponent("race-" + scenario)
    let sourceDir = batchRoot.appendingPathComponent("source")
    let targetDir = batchRoot.appendingPathComponent("target")
    let alternate = batchRoot.appendingPathComponent("alternate")

    for dir in [sourceDir, targetDir, alternate] {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    let first = sourceDir.appendingPathComponent("first.txt")
    let second = sourceDir.appendingPathComponent("second.txt")
    let existing = targetDir.appendingPathComponent("first.txt")
    try Data("incoming".utf8).write(to: first)
    try Data("second".utf8).write(to: second)
    try Data("keep existing".utf8).write(to: existing)
    let targetLink = batchRoot.appendingPathComponent("target-link")
    try fm.createSymbolicLink(at: targetLink, withDestinationURL: targetDir)
    let drag = TestDrag()
    #expect(drag.draggingPasteboard.writeObjects([first as NSURL, second as NSURL]))
    var reported: FileDropError?
    let fm = fm
    let controller = FileDropController(directoryURL: targetLink, allowsDrops: true, showError: { error, _, _ in reported = error as? FileDropError }, modifierFlags: { .option }, resolveConflict: { _, _ in
      #expect(throws: Never.self) {
        if scenario == "destination" {
          try fm.removeItem(at: targetLink)
          try fm.createSymbolicLink(at: targetLink, withDestinationURL: alternate)
        } else if scenario == "source" {
          try fm.moveItem(at: first, to: sourceDir.appendingPathComponent("original-first.txt"))
          try Data("new unrelated source".utf8).write(to: first)
        } else {
          try Data("changed by another app".utf8).write(to: existing)
        }
      }
      return .replace
    })
    try await waitUntil("drop callback", timeout: .seconds(5)) { controller.validateDrop(drag, on: targetLink) == .copy }
    #expect(controller.acceptDrop(drag, on: targetLink))
    try await waitUntil("drop callback", timeout: .seconds(5)) { reported != nil }
    let expected: FileDropError = scenario == "destination" ? .destinationChanged : scenario == "source" ? .sourceChanged : .conflictChanged
    #expect(reported == expected)
    let kept = try Data(contentsOf: existing)
    #expect(kept == Data((scenario == "existing" ? "changed by another app" : "keep existing").utf8))
    #expect(fm.fileExists(atPath: first.path) && fm.fileExists(atPath: second.path))
    _ = try await onFileQueue { true }
    #expect(!fm.fileExists(atPath: targetDir.appendingPathComponent("second.txt").path))
    let alternateContents = try fm.contentsOfDirectory(atPath: alternate.path)
    #expect(alternateContents.isEmpty)
    drag.draggingPasteboard.releaseGlobally()
  }

  // Mounts a small scratch APFS disk image. Run with:
  // FOLDERKIT_TEST_CROSS_VOLUME=1 swift test
  @Test(.enabled(if: ProcessInfo.processInfo.environment["FOLDERKIT_TEST_CROSS_VOLUME"] == "1"))
  func crossVolumeDropsCopyAndSurviveDiskFull() async throws {
    let volume = try TemporaryVolume(in: root, megabytes: 64)
    defer { volume.detach() }
    let other = volume.url

    let externalSource = from.appendingPathComponent("cross-volume.txt")
    try Data("cross-volume".utf8).write(to: externalSource)
    let remoteFacts = try await onFileQueue { FileDropFacts.read(sources: [externalSource], destination: other) }
    #expect(remoteFacts.sources[0].sameVolume == false && remoteFacts.canWrite)
    #expect(FileDropPolicy.action(facts: remoteFacts, allowed: all, modifiers: []) == .copy)
    let output = other.appendingPathComponent("cross-volume.txt")
    try await onFileQueue { try FileOperations.transfer(externalSource, to: output, move: false) }
    #expect(fm.fileExists(atPath: externalSource.path) && fm.fileExists(atPath: output.path))
    let moveOutput = other.appendingPathComponent("moved.txt")
    try await onFileQueue { try FileOperations.transfer(externalSource, to: moveOutput, move: true) }
    #expect(!fm.fileExists(atPath: externalSource.path) && fm.fileExists(atPath: moveOutput.path))

    // Force real write failures on the small test volume, rather than faking an error.
    let large = from.appendingPathComponent("too-large.bin")
    #expect(fm.createFile(atPath: large.path, contents: nil))
    let handle = try FileHandle(forWritingTo: large)
    let chunk = Data(repeating: 0x5a, count: 1024 * 1024)

    for _ in 0..<96 {
      try handle.write(contentsOf: chunk)
    }

    try handle.close()
    let protected = other.appendingPathComponent("keep-existing.bin")
    try Data("keep existing".utf8).write(to: protected)
    let replaceError = await #expect(throws: (any Error).self, "The test volume must be too small for this replacement") {
      try await onFileQueue { try FileOperations.replaceFile(large, at: protected, move: true) }
    }
    #expect((replaceError as? NSError)?.code == NSFileWriteOutOfSpaceError)
    #expect(fm.fileExists(atPath: large.path))
    let protectedData = try Data(contentsOf: protected)
    #expect(protectedData == Data("keep existing".utf8))
    let failedMove = other.appendingPathComponent("failed-move.bin")
    let moveError = await #expect(throws: (any Error).self, "The test volume must be too small for this move") {
      try await onFileQueue { try FileOperations.transfer(large, to: failedMove, move: true) }
    }
    #expect((moveError as? NSError)?.code == NSFileWriteOutOfSpaceError)
    #expect(fm.fileExists(atPath: large.path))
    let stillProtected = try Data(contentsOf: protected)
    #expect(stillProtected == protectedData)
    #expect(!fm.fileExists(atPath: failedMove.path), "A failed move must not leave a partial destination")
  }
}
