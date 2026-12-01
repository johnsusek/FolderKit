import AppKit
@testable import FolderKit
import Testing

extension FolderKitTests {
  @Suite final class FileOperationsTests {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let source: URL
    let destination: URL
    let payload = Data(repeating: 42, count: 1024 * 1024)

    init() throws {
      source = root.appending(path: "source", directoryHint: .isDirectory)
      destination = root.appending(path: "destination", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
      try payload.write(to: source.appending(path: "payload"))
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    // A queued main-thread callback must run while the worker is still busy.
    @Test func workerKeepsMainQueueResponsive() async throws {
      let source = source
      let destination = destination
      let gate = DispatchSemaphore(value: 0)
      var mainCallbackRan = false
      let copied: URL = try await withCheckedThrowingContinuation { continuation in
        FileOperations.run({
          #expect(!Thread.isMainThread)

          guard gate.wait(timeout: .now() + 5) == .success else {
            throw NSError(domain: "UI blocked", code: 1)
          }

          let target = UniqueDestination.url(forFilename: "copy", in: destination)
          try FileOperations.transfer(source, to: target, move: false)
          return target
        }) { result in
          #expect(Thread.isMainThread)
          continuation.resume(with: result)
        }
        DispatchQueue.main.async {
          mainCallbackRan = true
          gate.signal()
        }
      }
      #expect(mainCallbackRan)
      let copiedData = try Data(contentsOf: copied.appending(path: "payload"))
      #expect(copiedData == payload)
      #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func moveKeepsBothNames() async throws {
      let source = source
      let destination = destination
      try FileManager.default.createDirectory(at: destination.appending(path: "copy"), withIntermediateDirectories: true)
      let moved = try await onFileQueue {
        let target = UniqueDestination.url(forFilename: "copy", in: destination)
        #expect(target.lastPathComponent == "copy 2")
        try FileOperations.transfer(source, to: target, move: true)
        return target
      }
      #expect(!FileManager.default.fileExists(atPath: source.path))
      let movedData = try Data(contentsOf: moved.appending(path: "payload"))
      #expect(movedData == payload)
      #expect(!FileMoveSafety.canPlace(moved, in: moved.appending(path: "child")))
    }

    @Test func failureReachesTheMainThread() async {
      let vanished = root.appending(path: "vanished", directoryHint: .isDirectory)
      let missing = root.appending(path: "missing")
      let failed: Bool = await withCheckedContinuation { continuation in
        FileOperations.run({
          try FileOperations.transfer(vanished, to: missing, move: false)
        }) { result in
          #expect(Thread.isMainThread)

          if case .failure = result {
            continuation.resume(returning: true)
          } else {
            continuation.resume(returning: false)
          }
        }
      }
      #expect(failed)
    }

  }
}
