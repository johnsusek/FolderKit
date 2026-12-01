import AppKit

// MARK: - Unique Destination

/// Finder-style "Keep Both" naming: appends " 2", " 3", … to the basename when
/// the target already exists.
public enum UniqueDestination {
  public nonisolated static func url(forFilename filename: String, in directory: URL) -> URL {
    let initial = directory.appending(path: filename, directoryHint: .notDirectory)
    if !isOccupied(initial) { return initial }

    let nsName = filename as NSString
    let base = nsName.deletingPathExtension
    let pathExtension = nsName.pathExtension
    var index = 2
    while true {
      let candidateName = pathExtension.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(pathExtension)"
      let candidate = directory.appending(path: candidateName, directoryHint: .notDirectory)
      if !isOccupied(candidate) { return candidate }
      index += 1
    }
  }

  /// Unlike fileExists, attributes describe the link even when its target is gone.
  nonisolated private static func isOccupied(_ url: URL) -> Bool {
    if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { return true }
    // If metadata is denied, the copy/move itself will report that error.
    return (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))) != nil
  }
}

enum FileMoveSafety {
  nonisolated static func canPlace(_ sourceURL: URL, in destinationDirectoryURL: URL) -> Bool {
    let sourceIsLink = (try? FileManager.default.attributesOfItem(atPath: sourceURL.path(percentEncoded: false))[.type]) as? FileAttributeType == .typeSymbolicLink
    let sourceLocation = sourceIsLink
      ? resolvedLocation(sourceURL.deletingLastPathComponent()).appendingPathComponent(sourceURL.lastPathComponent)
      : resolvedLocation(sourceURL)
    return !resolvedLocation(destinationDirectoryURL).standardizedPath.isSameOrInside(sourceLocation.standardizedPath)
  }

  /// Resolve existing parents too when the final destination does not exist yet.
  nonisolated private static func resolvedLocation(_ url: URL) -> URL {
    var existing = url
    var suffix: [String] = []
    while !FileManager.default.fileExists(atPath: existing.path(percentEncoded: false)), existing.path != "/" {
      suffix.append(existing.lastPathComponent)
      existing.deleteLastPathComponent()
    }
    return suffix.reversed().reduce(existing.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }
  }
}

public enum FolderItemRenamer {
  public static func rename(
    sourceURL: URL,
    newName: String,
    access: SecurityScopedURLAccess?,
    showError: @escaping (Error, FileAction, String?) -> Void
  ) {
    let trimmedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty, trimmedName != sourceURL.lastPathComponent else { return }
    guard !trimmedName.contains("/"), !trimmedName.contains(":"),
          trimmedName != ".", trimmedName != ".."
    else {
      showError(
        NSError(domain: NSCocoaErrorDomain, code: NSFileWriteInvalidFileNameError),
        .rename,
        sourceURL.lastPathComponent
      )
      return
    }

    let destinationURL = sourceURL.deletingLastPathComponent().appending(path: trimmedName, directoryHint: .notDirectory)
    FileOperations.run(retaining: access, {
      try FileOperations.transfer(sourceURL, to: destinationURL, move: true)
      // Before any listing can see the new name, so the item keeps its place.
      ManualSortOrder.rename(sourceURL.lastPathComponent, to: destinationURL.lastPathComponent, in: sourceURL.deletingLastPathComponent())
    }) { result in
      if case let .failure(error) = result { return showError(error, .rename, sourceURL.lastPathComponent) }
      FileOperations.didMove(from: sourceURL, to: destinationURL)
    }
  }
}
