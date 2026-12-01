import Foundation

public nonisolated struct BatchFailure: Sendable {
  public let url: URL
  public let error: any Error
}

/// What a batch of file operations did, item by item.
public nonisolated struct BatchOutcome: Sendable {
  public var succeeded: [URL] = []
  public var failures: [BatchFailure] = []
}

/// Blocking file calls use a serial queue, never the main actor or Swift's
/// cooperative executor. Serial writes also keep our Keep Both names ordered.
public enum FileOperations {
  /// Posted with the removed `[URL]` as its object.
  public static let itemsRemoved = Notification.Name("FolderKit.itemsRemoved")
  /// Posted with a `[URL: URL]` of old to new locations as its object.
  public static let itemsMoved = Notification.Name("FolderKit.itemsMoved")

  /// Publish before returning control to the user or starting another listing.
  public static func didRemove(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    NotificationCenter.default.post(name: itemsRemoved, object: urls)
  }

  static func didMove(from source: URL, to destination: URL) {
    NotificationCenter.default.post(name: itemsMoved, object: [source: destination])
  }

  nonisolated private static let queue = DispatchQueue(label: "net.johnsolo.FolderKit.files", qos: .userInitiated)

  /// Runs `work` on every item, carrying on past failures.
  public nonisolated static func each(_ urls: [URL], _ work: (URL) throws -> Void) -> BatchOutcome {
    var outcome = BatchOutcome()

    for url in urls {
      do {
        try work(url)
        outcome.succeeded.append(url)
      } catch {
        outcome.failures.append(BatchFailure(url: url, error: error))
      }
    }

    return outcome
  }

  /// Copies an item beside itself as Finder's Duplicate names it: "name
  /// copy.ext", then "name copy 2.ext".
  public nonisolated static func duplicate(_ source: URL) throws -> URL {
    let baseName = source.deletingPathExtension().lastPathComponent
    let pathExtension = source.pathExtension
    let copyBase = String(localized: "\(baseName) copy", bundle: .module, comment: "The name of a duplicate, as Finder names it")
    let copyName = pathExtension.isEmpty ? copyBase : "\(copyBase).\(pathExtension)"
    let destination = UniqueDestination.url(forFilename: copyName, in: source.deletingLastPathComponent())
    try transfer(source, to: destination, move: false)
    return destination
  }

  /// Zips several items into one archive in `directory`, named as Finder
  /// names it: "Archive.zip", then "Archive 2.zip". The items are cloned
  /// into a staging folder of the archive's name, which the file
  /// coordinator zips, so the archive opens to that folder.
  public nonisolated static func archive(_ sources: [URL], in directory: URL) throws -> URL {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let fm = FileManager.default
    let destination = UniqueDestination.url(forFilename: String(localized: "Archive", bundle: .module, comment: "The name of a new zip archive, as Finder names it") + ".zip", in: directory)
    let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: directory, create: true)
    defer { try? fm.removeItem(at: staging) }
    let folder = staging.appending(path: destination.deletingPathExtension().lastPathComponent, directoryHint: .isDirectory)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)

    for source in sources {
      let accessing = source.startAccessingSecurityScopedResource()
      defer { if accessing { source.stopAccessingSecurityScopedResource() } }
      try fm.copyItem(at: source, to: folder.appending(path: source.lastPathComponent))
    }

    var coordinationError: NSError?
    var operationError: Error?
    // The zip exists only while the accessor runs.
    NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { zip in
      do { try fm.moveItem(at: zip, to: destination) } catch { operationError = error }
    }
    if let error = coordinationError ?? operationError { throw error }
    return destination
  }

  /// Operations started and not yet finished. Don't drop stale paths kept
  /// elsewhere meanwhile: a rename or move may still be on its way to moving them.
  public private(set) static var pendingCount = 0

  public static func run<Value: Sendable>(
    retaining access: SecurityScopedURLAccess? = nil,
    _ work: @escaping @Sendable () throws -> Value,
    completion: @escaping @MainActor (Result<Value, Error>) -> Void
  ) {
    pendingCount += 1
    queue.async {
      dispatchPrecondition(condition: .notOnQueue(.main))
      let result = Result { try work() }
      DispatchQueue.main.async {
        pendingCount -= 1
        withExtendedLifetime(access) { completion(result) }
      }
    }
  }

  /// Finder aliases use bookmark files, not Unix symbolic links.
  public nonisolated static func createAlias(_ source: URL, at destination: URL) throws {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let started = source.startAccessingSecurityScopedResource()
    defer { if started { source.stopAccessingSecurityScopedResource() } }
    let data = try source.bookmarkData(options: [.suitableForBookmarkFile],
                                       includingResourceValuesForKeys: nil, relativeTo: nil)
    let fm = FileManager.default
    let staging = destination.deletingLastPathComponent().appendingPathComponent(".FolderKit-alias-" + UUID().uuidString)
    try fm.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: staging) }
    let stagedAlias = staging.appendingPathComponent("alias")
    try URL.writeBookmarkData(data, to: stagedAlias)
    // moveItem refuses existing names, including broken links. Bookmark writing alone may replace them.
    try fm.moveItem(at: stagedAlias, to: destination)
  }

  /// Prepare the new file first, then commit it with a coordinated replacement.
  /// Folder merging and replacing nonempty folders need a separate workflow.
  public nonisolated static func replaceFile(_ source: URL, at destination: URL, move: Bool) throws {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let started = source.startAccessingSecurityScopedResource()
    defer { if started { source.stopAccessingSecurityScopedResource() } }
    let fm = FileManager.default
    let coordinator = NSFileCoordinator()
    var coordinationError: NSError?
    var operationError: Error?
    let accessor: (URL, URL) -> Void = { source, destination in
      do {
        guard (try fm.attributesOfItem(atPath: source.path(percentEncoded: false))[.type] as? FileAttributeType) == .typeRegular,
              (try fm.attributesOfItem(atPath: destination.path(percentEncoded: false))[.type] as? FileAttributeType) == .typeRegular
        else { throw CocoaError(.fileWriteUnsupportedScheme) }
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: destination, create: true)
        defer { try? fm.removeItem(at: staging) }
        let replacement = staging.appendingPathComponent(source.lastPathComponent)
        try fm.copyItem(at: source, to: replacement)
        _ = try fm.replaceItemAt(destination, withItemAt: replacement, options: .usingNewMetadataOnly)
        if move {
          coordinator.item(at: source, willMoveTo: destination)
          try fm.removeItem(at: source)
          coordinator.item(at: source, didMoveTo: destination)
        }
      } catch { operationError = error }
    }
    if move {
      coordinator.coordinate(writingItemAt: source, options: .forMoving,
                             writingItemAt: destination, options: .forReplacing,
                             error: &coordinationError, byAccessor: accessor)
    } else {
      coordinator.coordinate(readingItemAt: source, options: [],
                             writingItemAt: destination, options: .forReplacing,
                             error: &coordinationError, byAccessor: accessor)
    }
    if let error = coordinationError ?? operationError { throw error }
  }

  /// Coordination may wait for cloud downloads or other apps; callers must
  /// already be on a worker queue. Keep each coordinator on that same thread.
  public nonisolated static func transfer(_ source: URL, to destination: URL, move: Bool) throws {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let accessing = source.startAccessingSecurityScopedResource()
    defer { if accessing { source.stopAccessingSecurityScopedResource() } }
    let coordinator = NSFileCoordinator()
    var coordinationError: NSError?
    var operationError: Error?
    let accessor: (URL, URL) -> Void = { source, destination in
      do {
        if move {
          coordinator.item(at: source, willMoveTo: destination)
          try FileManager.default.moveItem(at: source, to: destination)
          coordinator.item(at: source, didMoveTo: destination)
        } else {
          try FileManager.default.copyItem(at: source, to: destination)
        }
      } catch { operationError = error }
    }
    if move {
      coordinator.coordinate(writingItemAt: source, options: .forMoving,
                             writingItemAt: destination, options: [], error: &coordinationError, byAccessor: accessor)
    } else {
      coordinator.coordinate(readingItemAt: source, options: [],
                             writingItemAt: destination, options: [], error: &coordinationError, byAccessor: accessor)
    }
    if let error = coordinationError ?? operationError { throw error }
  }
}
