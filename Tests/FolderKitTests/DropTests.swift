import AppKit
@testable import FolderKit
import Testing

extension FolderKitTests {
  @Suite final class DropTests {
    let all: NSDragOperation = [.copy, .move, .link]
    let fm = FileManager.default
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("FolderKitDrops-" + UUID().uuidString)
    let from: URL
    let to: URL
    let file: URL

    init() throws {
      from = root.appendingPathComponent("from")
      to = root.appendingPathComponent("to")
      file = from.appendingPathComponent("file.txt")
      try fm.createDirectory(at: from, withIntermediateDirectories: true)
      try fm.createDirectory(at: to, withIntermediateDirectories: true)
      try Data("original".utf8).write(to: file)
    }

    deinit { try? FileManager.default.removeItem(at: root) }


    @Test func policyFollowsFinderRules() {
      let destination = URL(fileURLWithPath: "/tmp/drop-destination")

      func source(same: Bool? = true, movable: Bool = true, readable: Bool = true, safe: Bool = true, parent: Bool = false) -> FileDropSourceFacts {
        FileDropSourceFacts(url: URL(fileURLWithPath: "/tmp/source"), sameVolume: same, canRead: readable, canMove: movable, canPlace: safe, sameParent: parent)
      }

      func action(_ source: FileDropSourceFacts, _ keys: NSEvent.ModifierFlags = [], _ allowed: NSDragOperation = [.copy, .move, .link]) -> FileDropAction? {
        FileDropPolicy.action(facts: FileDropFacts(destination: destination, canWrite: true, sources: [source]), allowed: allowed, modifiers: keys)
      }

      #expect(action(source()) == .move)
      #expect(action(source(same: false)) == .copy)
      #expect(action(source(), .option) == .copy)
      #expect(action(source(same: false), .command) == .move)
      #expect(action(source(), [.option, .command]) == .alias)
      #expect(action(source(same: false), [.option, .command]) == .alias)
      #expect(action(source(), [], .copy) == .copy)
      #expect(action(source(same: false), [], .move) == nil)
      #expect(action(source(), [], .link) == .alias)
      #expect(action(source(), .option, .move) == nil)
      #expect(action(source(), .command, .copy) == nil)
      #expect(action(source(), [.option, .command], [.copy, .move]) == nil)
      #expect(action(source(same: nil)) == .copy)
      #expect(action(source(same: nil), [], .move) == nil)
      #expect(action(source(movable: false)) == .copy)
      #expect(action(source(movable: false), .command) == nil)
      #expect(action(source(readable: false)) == nil)
      #expect(action(source(safe: false)) == nil)
      #expect(action(source(safe: false), .option) == nil)
      #expect(action(source(safe: false), [.option, .command]) == .alias)
      #expect(action(source(parent: true)) == nil)
      #expect(action(source(parent: true), .option) == .copy)
      #expect(action(source(), [], .generic) == nil)
      #expect(action(source(), .shift) == .move)
      let mixed = FileDropFacts(destination: destination, canWrite: true, sources: [source(), source(same: false)])
      #expect(FileDropPolicy.action(facts: mixed, allowed: all, modifiers: []) == .copy)
      #expect(FileDropPolicy.action(facts: mixed, allowed: all, modifiers: .command) == .move)
      let unwritable = FileDropFacts(destination: destination, canWrite: false, sources: [source()])
      #expect(FileDropPolicy.action(facts: unwritable, allowed: all, modifiers: []) == nil)
    }

    @Test func realVolumeFactsRefuseSameParentAndDescendants() async throws {
      let file = file
      let from = from
      let to = to
      let root = root
      let local = try await onFileQueue { FileDropFacts.read(sources: [file], destination: to) }
      #expect(local.canWrite && local.sources[0].sameVolume == true)
      #expect(FileDropPolicy.action(facts: local, allowed: all, modifiers: []) == .move)
      let sameParent = try await onFileQueue { FileDropFacts.read(sources: [file], destination: from) }
      #expect(FileDropPolicy.action(facts: sameParent, allowed: all, modifiers: []) == nil)
      let selfDrop = try await onFileQueue { FileDropFacts.read(sources: [root], destination: to) }
      #expect(FileDropPolicy.action(facts: selfDrop, allowed: all, modifiers: []) == nil)
      let destinationLink = root.appendingPathComponent("destination-link")
      try fm.createSymbolicLink(at: destinationLink, withDestinationURL: to)
      let throughLink = try await onFileQueue { FileDropFacts.read(sources: [file], destination: destinationLink) }
      #expect(throughLink.canWrite && throughLink.sources[0].sameVolume == true)
    }

    @Test func aliasesNeverReplaceExistingItems() async throws {
      let file = file
      let alias = to.appendingPathComponent("file alias")
      try await onFileQueue { try FileOperations.createAlias(file, at: alias) }
      let flags = try alias.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey])
      #expect(flags.isAliasFile == true && flags.isSymbolicLink != true)
      let original = try URL(resolvingAliasFileAt: alias, options: [.withoutUI, .withoutMounting])
      #expect(original.resolvingSymlinksInPath().path == file.resolvingSymlinksInPath().path)
      let broken = to.appendingPathComponent("broken alias")
      try fm.createSymbolicLink(atPath: broken.path, withDestinationPath: "missing")
      await #expect(throws: (any Error).self, "Alias creation must not replace a broken link") {
        try await onFileQueue { try FileOperations.createAlias(file, at: broken) }
      }
      #expect((try? fm.destinationOfSymbolicLink(atPath: broken.path)) == "missing")
      await #expect(throws: (any Error).self, "Alias creation must not replace an existing alias") {
        try await onFileQueue { try FileOperations.createAlias(file, at: alias) }
      }
    }

    @Test func replacementKeepsExistingFileOnSourceFailure() async throws {
      let file = file
      let replacement = to.appendingPathComponent("file.txt")
      try Data("old".utf8).write(to: replacement)
      try await onFileQueue { try FileOperations.replaceFile(file, at: replacement, move: false) }
      let replacementData = try Data(contentsOf: replacement)
      #expect(replacementData == Data("original".utf8) && fm.fileExists(atPath: file.path))
      try Data("moved".utf8).write(to: file)
      try await onFileQueue { try FileOperations.replaceFile(file, at: replacement, move: true) }
      let movedData = try Data(contentsOf: replacement)
      #expect(movedData == Data("moved".utf8) && !fm.fileExists(atPath: file.path))
      let missing = from.appendingPathComponent("missing")
      await #expect(throws: (any Error).self, "A missing source must fail") {
        try await onFileQueue { try FileOperations.replaceFile(missing, at: replacement, move: true) }
      }
      let unchangedData = try Data(contentsOf: replacement)
      #expect(unchangedData == movedData)
    }

    // Exercise the actual menu view in a panel, rather than only the planner.
    @Test(arguments: [NSEvent.ModifierFlags(), .option, [.option, .command]])
    func controllerFeedbackMatchesTheAction(keys: NSEvent.ModifierFlags) async throws {
      let incoming = from.appendingPathComponent("controller.txt")
      try Data("incoming".utf8).write(to: incoming)
      let drag = TestDrag()
      #expect(drag.draggingPasteboard.writeObjects([incoming as NSURL]))
      let controller = FileDropController(directoryURL: to, allowsDrops: true, showError: { error, _, _ in Issue.record("Unexpected error: \(error)") }, modifierFlags: { keys })
      let expected: NSDragOperation = keys.contains(.command) ? .link : keys.contains(.option) ? .copy : .move
      try await waitUntil("drop callback", timeout: .seconds(5)) { controller.validateDrop(drag, on: to) == expected }
      #expect(controller.acceptDrop(drag, on: to))
      let output = to.appendingPathComponent(incoming.lastPathComponent)
      try await waitUntil("drop callback", timeout: .seconds(5)) { fm.fileExists(atPath: output.path) }

      if expected == .link {
        #expect((try? output.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true)
      }

      #expect(fm.fileExists(atPath: incoming.path) == (expected != .move))
      drag.draggingPasteboard.releaseGlobally()
    }

    @Test(arguments: [FileDropConflictChoice.keepBoth, .skip, .stop, .replace])
    func conflictChoicesBehaveAsChosen(choice: FileDropConflictChoice) async throws {
      let incoming = from.appendingPathComponent("conflict.txt")
      let output = to.appendingPathComponent(incoming.lastPathComponent)
      try Data("new".utf8).write(to: incoming)
      try Data("existing".utf8).write(to: output)
      let drag = TestDrag()
      #expect(drag.draggingPasteboard.writeObjects([incoming as NSURL]))
      var asked = false
      let controller = FileDropController(directoryURL: to, allowsDrops: true, showError: { error, _, _ in Issue.record("Unexpected error: \(error)") }, modifierFlags: { .option }, resolveConflict: { _, canReplace in
        #expect(canReplace)
        asked = true
        return choice
      })
      try await waitUntil("drop callback", timeout: .seconds(5)) { controller.validateDrop(drag, on: to) == .copy }
      #expect(controller.acceptDrop(drag, on: to))
      let duplicate = to.appendingPathComponent("conflict 2.txt")
      // Skip and Stop end the drop as the prompt answers; the others end once
      // their file lands, which replaceItemAt swaps in whole.
      try await waitUntil("drop finished", timeout: .seconds(5)) {
        switch choice {
        case .keepBoth: fm.fileExists(atPath: duplicate.path)
        case .replace: (try? Data(contentsOf: output)) == Data("new".utf8)
        default: asked
        }
      }
      #expect(asked && fm.fileExists(atPath: incoming.path))
      let outputData = try Data(contentsOf: output)
      #expect(outputData == Data((choice == .replace ? "new" : "existing").utf8))
      #expect(fm.fileExists(atPath: duplicate.path) == (choice == .keepBoth))
      drag.draggingPasteboard.releaseGlobally()
    }

    /// Move All to Folder moves what can go, asks on a clash, leaves items
    /// already there, and refuses a folder into itself before moving anything.
    @Test func moveToAFolderAsksOnClashesAndRefusesItself() async throws {
      let clash = from.appendingPathComponent("clash.txt")
      let inside = to.appendingPathComponent("inside.txt")
      try Data("incoming".utf8).write(to: clash)
      try Data("existing".utf8).write(to: to.appendingPathComponent("clash.txt"))
      try Data("there".utf8).write(to: inside)
      var errors: [Error] = []
      let controller = FileDropController(directoryURL: from, allowsDrops: true, showError: { error, _, _ in errors.append(error) }, resolveConflict: { _, _ in .keepBoth })
      controller.move([file, clash, inside], to: to)
      try await waitUntil("move finished", timeout: .seconds(5)) { fm.fileExists(atPath: to.appendingPathComponent("clash 2.txt").path) }
      #expect(fm.fileExists(atPath: to.appendingPathComponent("file.txt").path) && !fm.fileExists(atPath: file.path))
      #expect(fm.fileExists(atPath: inside.path) && errors.isEmpty)

      try fm.createDirectory(at: to.appendingPathComponent("Nested"), withIntermediateDirectories: false)
      controller.move([from, to], to: to.appendingPathComponent("Nested"))
      try await waitUntil("refusal", timeout: .seconds(5)) { errors.contains { ($0 as? FileDropError) == .cannotMove } }
      #expect(fm.fileExists(atPath: from.path), "nothing moved")
    }

    @Test func missingTargetsAndUnreadablePayloadsReject() throws {
      let rejectionSource = from.appendingPathComponent("reject-me.txt")
      try Data("keep me".utf8).write(to: rejectionSource)
      let rejectionDrag = TestDrag()
      #expect(rejectionDrag.draggingPasteboard.writeObjects([rejectionSource as NSURL]))
      let rejecting = FileDropController(directoryURL: to, allowsDrops: true, showError: { _, _, _ in Issue.record("Rejected drops must not start a transfer") }, modifierFlags: { .option })

      #expect(rejecting.validateDrop(rejectionDrag, on: nil) == [])
      #expect(!rejecting.acceptDrop(rejectionDrag, on: nil))

      #expect(!fm.fileExists(atPath: to.appendingPathComponent(rejectionSource.lastPathComponent).path))
      #expect(fm.fileExists(atPath: rejectionSource.path))

      // Refuse mixed payloads as a whole instead of silently accepting only the URLs.
      for mixed in [false, true] {
        let drag = TestDrag()
        let promised = NSPasteboardItem()
        promised.setString("export.txt", forType: NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"))
        let fileItem = NSPasteboardItem()
        fileItem.setString(rejectionSource.absoluteString, forType: .fileURL)
        #expect(drag.draggingPasteboard.writeObjects(mixed ? [fileItem, promised] : [promised]))
        #expect(rejecting.validateDrop(drag, on: to) == [])
        #expect(!rejecting.acceptDrop(drag, on: to))
        drag.draggingPasteboard.releaseGlobally()
      }

      rejectionDrag.draggingPasteboard.releaseGlobally()
    }

    // Text and web links become Finder clippings and .webloc files, as on the Desktop.
    @Test func textAndLinkDropsWriteClippingAndWebloc() async throws {
      let contentFolder = to.appendingPathComponent("content-drops")
      try fm.createDirectory(at: contentFolder, withIntermediateDirectories: true)
      let link = NSPasteboardItem()
      link.setString("https://example.com/page", forType: .URL)
      link.setString("Example: Page", forType: NSPasteboard.PasteboardType("public.url-name"))
      let snippet = NSPasteboardItem()
      snippet.setString("let x = 1\nlet y = 2", forType: .string)

      for (item, name) in [(link, "Example- Page.webloc"), (snippet, "let x = 1.textClipping")] {
        let drag = TestDrag()
        #expect(drag.draggingPasteboard.writeObjects([item]))
        let controller = FileDropController(directoryURL: contentFolder, allowsDrops: true, showError: { error, _, _ in Issue.record("Unexpected error: \(error)") })
        try await waitUntil("drop callback", timeout: .seconds(5)) { controller.validateDrop(drag, on: contentFolder) == .copy }
        #expect(controller.acceptDrop(drag, on: contentFolder))
        let written = contentFolder.appendingPathComponent(name)
        var plist: [String: Any]?
        try await waitUntil("written file", timeout: .seconds(5)) {
          plist = (try? Data(contentsOf: written)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
          return plist != nil
        }

        if name.hasSuffix("webloc") {
          #expect(plist?["URL"] as? String == "https://example.com/page")
        } else {
          #expect((plist?["UTI-Data"] as? [String: Any])?["public.utf8-plain-text"] as? String == "let x = 1\nlet y = 2")
        }

        drag.draggingPasteboard.releaseGlobally()
      }
    }
  }
}
