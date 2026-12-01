import AppKit

nonisolated enum FileDropAction: Sendable {
  case copy, move, alias

  var operation: NSDragOperation {
    switch self {
    case .copy: return .copy
    case .move: return .move
    case .alias: return .link
    }
  }

  var fileAction: FileAction {
    switch self {
    case .copy: return .copy
    case .move: return .move
    case .alias: return .makeAlias
    }
  }
}

nonisolated struct FileDropIdentity: Equatable, Sendable {
  let device: UInt64
  let file: UInt64

  static func read(_ attributes: [FileAttributeKey: Any]?) -> Self? {
    guard let device = attributes?[.systemNumber] as? NSNumber,
          let file = attributes?[.systemFileNumber] as? NSNumber else { return nil }
    return Self(device: device.uint64Value, file: file.uint64Value)
  }
}

nonisolated enum FileDropError: Error, LocalizedError {
  case destinationChanged, destinationUnavailable, sourceChanged, sourceUnavailable, actionChanged, conflictChanged, cannotMove

  var errorDescription: String? {
    switch self {
    case .destinationChanged: return String(localized: "The destination changed during the drop. This item was not transferred. Try the drop again.", bundle: .module)
    case .destinationUnavailable: return String(localized: "The destination is no longer available or writable. This item was not transferred.", bundle: .module)
    case .sourceChanged: return String(localized: "The source item changed during the drop. This item was not transferred. Try the drop again.", bundle: .module)
    case .sourceUnavailable: return String(localized: "The source item is no longer available or readable. This item was not transferred.", bundle: .module)
    case .conflictChanged: return String(localized: "The existing destination item changed while you chose an action. This item was not transferred. Try the drop again.", bundle: .module)
    case .actionChanged: return String(localized: "The requested action is no longer possible. This item was not transferred. Try the drop again.", bundle: .module)
    case .cannotMove: return String(localized: "A folder can't move into itself, and locked items can't move. Nothing was moved.", bundle: .module)
    }
  }
}

nonisolated struct FileDropSourceFacts: Sendable {
  let url: URL
  let sameVolume: Bool?
  let canRead: Bool
  let canMove: Bool
  let canPlace: Bool
  let sameParent: Bool
  var identity: FileDropIdentity? = nil
}

nonisolated struct FileDropFacts: Sendable {
  let destination: URL
  let canWrite: Bool
  let sources: [FileDropSourceFacts]
  var destinationIdentity: FileDropIdentity? = nil
  var resolvedDestination: URL? = nil

  /// Reads can wait for disks or servers. Never call from a drag-update callback.
  static func read(sources: [URL], destination: URL) -> Self {
    let fm = FileManager.default
    let destinationAccess = destination.startAccessingSecurityScopedResource()
    defer { if destinationAccess { destination.stopAccessingSecurityScopedResource() } }
    let resolvedDestination = destination.resolvingSymlinksInPath()
    let destinationAttributes = try? fm.attributesOfItem(atPath: resolvedDestination.path(percentEncoded: false))
    let destinationIdentity = FileDropIdentity.read(destinationAttributes)
    let destinationValues = try? resolvedDestination.resourceValues(forKeys: [
      .isDirectoryKey, .isPackageKey, .volumeIdentifierKey, .volumeIsReadOnlyKey
    ])
    let canWrite = destinationIdentity != nil && destinationValues?.isDirectory == true
      && destinationValues?.isPackage != true && destinationValues?.volumeIsReadOnly != true
      && fm.isWritableFile(atPath: destination.path(percentEncoded: false))
    let destinationVolume = destinationValues?.volumeIdentifier as? NSObject
    let facts = sources.map { url -> FileDropSourceFacts in
      let started = url.startAccessingSecurityScopedResource()
      defer { if started { url.stopAccessingSecurityScopedResource() } }
      let path = url.path(percentEncoded: false)
      let attributes = try? fm.attributesOfItem(atPath: path)
      let type = attributes?[.type] as? FileAttributeType
      let isLink = type == .typeSymbolicLink
      let supported = type == .typeRegular || type == .typeDirectory || isLink
      let values = try? url.resourceValues(forKeys: [.isVolumeKey, .isUserImmutableKey, .isSystemImmutableKey])
      // A link belongs to its containing volume, even when its target does not.
      let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
      let volume = (try? parent.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
      let sameVolume = volume.flatMap { sourceVolume in destinationVolume.map { sourceVolume.isEqual($0) } }
      var relationship = FileManager.URLRelationship.other
      let sameParent = (try? fm.getRelationship(&relationship, ofDirectoryAt: parent,
                                               toItemAt: destination.resolvingSymlinksInPath())) != nil
        && relationship == .same
      let isVolume = values?.isVolume == true
      var safe = FileMoveSafety.canPlace(url, in: destination)
      if type == .typeDirectory {
        var containment = FileManager.URLRelationship.other
        if (try? fm.getRelationship(&containment, ofDirectoryAt: url.resolvingSymlinksInPath(),
                                    toItemAt: destination.resolvingSymlinksInPath())) != nil,
           containment != .other { safe = false }
      }
      return FileDropSourceFacts(url: url, sameVolume: sameVolume,
        canRead: supported && FileDropIdentity.read(attributes) != nil && !isVolume && (isLink || fm.isReadableFile(atPath: path)),
        canMove: !isVolume && values?.isUserImmutable != true && values?.isSystemImmutable != true
          && fm.isDeletableFile(atPath: path),
        canPlace: safe, sameParent: sameParent, identity: FileDropIdentity.read(attributes))
    }
    return Self(destination: destination, canWrite: canWrite, sources: facts,
                destinationIdentity: destinationIdentity, resolvedDestination: resolvedDestination)
  }
}

nonisolated enum FileDropPolicy {
  static func action(facts: FileDropFacts, allowed: NSDragOperation,
                     modifiers: NSEvent.ModifierFlags) -> FileDropAction? {
    guard facts.canWrite, !facts.sources.isEmpty, facts.sources.allSatisfy(\.canRead) else { return nil }
    let option = modifiers.contains(.option)
    let command = modifiers.contains(.command)
    let action: FileDropAction
    if option && command {
      action = .alias
    } else if option {
      action = .copy
    } else if command {
      action = .move
    } else if facts.sources.allSatisfy({ $0.sameVolume == true && $0.canMove }), allowed.contains(.move) {
      action = .move
    } else if allowed.contains(.copy) {
      // Unknown volume identity never justifies a default destructive move.
      action = .copy
    } else if allowed == .link {
      action = .alias
    } else {
      return nil
    }
    guard allowed.contains(action.operation) else { return nil }
    // Aliases can point to their own parent without recursively copying it.
    if action != .alias, !facts.sources.allSatisfy(\.canPlace) { return nil }
    if action == .move {
      guard facts.sources.allSatisfy(\.canMove), !facts.sources.allSatisfy(\.sameParent) else { return nil }
    }
    return action
  }
}

public nonisolated enum FileDropConflictChoice: Sendable { case proceed, keepBoth, skip, stop, replace }

public final class FileDropController {
  private let access: SecurityScopedURLAccess?
  /// The folder this controller is the drop target for.
  public let directoryURL: URL
  private let allowsDrops: Bool
  private let showError: (Error, FileAction, String?) -> Void
  private let modifierFlags: () -> NSEvent.ModifierFlags
  private let resolveConflict: ((String, Bool) -> FileDropConflictChoice)?
  private struct ProbeKey: Hashable {
    let sources: [URL]
    let destination: URL
  }
  private var sequence: Int?
  private var facts: [ProbeKey: FileDropFacts] = [:]
  private var pending = Set<ProbeKey>()
  private var advertised: (key: ProbeKey, action: FileDropAction)?
  private var acceptedSequence: Int?

  public init(access: SecurityScopedURLAccess? = nil, directoryURL: URL, allowsDrops: Bool,
       showError: @escaping (Error, FileAction, String?) -> Void,
       modifierFlags: @escaping () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags },
       resolveConflict: ((String, Bool) -> FileDropConflictChoice)? = nil) {
    self.access = access
    self.directoryURL = directoryURL
    self.allowsDrops = allowsDrops
    self.showError = showError
    self.modifierFlags = modifierFlags
    self.resolveConflict = resolveConflict
  }

  /// What a drop on `directoryURL` itself would do.
  public func validateDrop(_ info: NSDraggingInfo) -> NSDragOperation { validateDrop(info, on: directoryURL) }

  public func acceptDrop(_ info: NSDraggingInfo) -> Bool { acceptDrop(info, on: directoryURL) }

  /// What a drop on `destination`, `directoryURL` or a folder in it, would do; nil refuses it.
  public func validateDrop(_ info: NSDraggingInfo, on destination: URL?) -> NSDragOperation {
    guard let destination else {
      advertised = nil
      return []
    }
    return validateDrop(info, destination: destination)
  }

  public func acceptDrop(_ info: NSDraggingInfo, on destination: URL?) -> Bool {
    guard let destination else {
      advertised = nil
      return false
    }
    return acceptDrop(info, destination: destination)
  }

  private func validateDrop(_ info: NSDraggingInfo, destination: URL) -> NSDragOperation {
    advertised = nil
    guard allowsDrops, acceptedSequence != info.draggingSequenceNumber else { return [] }
    let sources = draggedFileURLs(from: info.draggingPasteboard)
    // Non-file content always becomes new files, so it only needs a writable destination.
    let contentOperation = sources.isEmpty ? DroppedContent.operation(for: info) : []
    guard !sources.isEmpty || contentOperation != [] else { return [] }
    if sequence != info.draggingSequenceNumber {
      sequence = info.draggingSequenceNumber
      facts.removeAll()
      pending.removeAll()
    }
    let key = ProbeKey(sources: sources, destination: destination)
    if let known = facts[key], sources.isEmpty {
      guard known.canWrite else { return [] }
      advertised = (key, .copy)
      return contentOperation
    }
    if let known = facts[key] {
      guard let action = FileDropPolicy.action(facts: known, allowed: info.draggingSourceOperationMask,
                                              modifiers: modifierFlags()) else { return [] }
      advertised = (key, action)
      return action.operation
    }
    if pending.insert(key).inserted {
      let expectedSequence = sequence
      FileOperations.run(retaining: access, {
        FileDropFacts.read(sources: sources, destination: destination)
      }) { [weak self] result in
        guard let self, self.sequence == expectedSequence else { return }
        self.pending.remove(key)
        if case let .success(known) = result { self.facts[key] = known }
      }
    }
    // AppKit requests periodic drag updates, including while the pointer is still.
    return []
  }

  private func acceptDrop(_ info: NSDraggingInfo, destination: URL) -> Bool {
    guard allowsDrops, acceptedSequence != info.draggingSequenceNumber else { return false }
    let sources = draggedFileURLs(from: info.draggingPasteboard)
    let key = ProbeKey(sources: sources, destination: destination)
    if sources.isEmpty {
      guard sequence == info.draggingSequenceNumber, facts[key]?.canWrite == true, advertised?.key == key,
            let content = DroppedContent.read(from: info.draggingPasteboard)
      else { advertised = nil; return false }
      advertised = nil
      acceptedSequence = info.draggingSequenceNumber
      content.write(to: destination, retaining: access) { [self] name, error in
        if let error { showError(error, .copy, name) }
      }
      return true
    }
    let allowed = info.draggingSourceOperationMask
    let modifiers = modifierFlags()
    guard sequence == info.draggingSequenceNumber, let known = facts[key],
          let action = FileDropPolicy.action(facts: known, allowed: allowed, modifiers: modifiers),
          let advertised, advertised.key == key, advertised.action == action,
          known.destinationIdentity != nil
    else { self.advertised = nil; return false }
    self.advertised = nil
    acceptedSequence = info.draggingSequenceNumber
    // Recheck on the worker before writing; files and permissions can change mid-drag.
    FileOperations.run(retaining: access, {
      FileDropFacts.read(sources: sources, destination: destination)
    }) { [self] result in
      do {
        let current = try result.get()
        try checkUnchanged(current, since: known)
        guard FileDropPolicy.action(facts: current, allowed: allowed, modifiers: modifiers) == action
        else { throw FileDropError.actionChanged }
        perform(current.sources[...], destination: destination, approved: current, action: action)
      } catch {
        showError(error, action.fileAction, nil)
      }
    }
    return true
  }

  /// Moves `urls` into `destination` as a Command-drag there does, asking
  /// on each name clash. Items already in it stay; any item that can't move
  /// stops the whole move before it starts.
  public func move(_ urls: [URL], to destination: URL) {
    FileOperations.run(retaining: access, {
      FileDropFacts.read(sources: urls, destination: destination)
    }) { [self] result in
      do {
        let facts = try result.get()
        guard facts.canWrite else { throw FileDropError.destinationUnavailable }
        let sources = facts.sources.filter { !$0.sameParent }
        guard !sources.isEmpty else { return }
        guard sources.allSatisfy({ $0.canRead && $0.canMove && $0.canPlace }) else { throw FileDropError.cannotMove }
        perform(sources[...], destination: destination, approved: facts, action: .move)
      } catch {
        showError(error, .move, nil)
      }
    }
  }

  private func checkUnchanged(_ current: FileDropFacts, since approved: FileDropFacts) throws {
    guard current.canWrite else { throw FileDropError.destinationUnavailable }
    guard current.destinationIdentity == approved.destinationIdentity,
          current.resolvedDestination == approved.resolvedDestination else { throw FileDropError.destinationChanged }
    guard current.sources.allSatisfy(\.canRead) else { throw FileDropError.sourceUnavailable }
    guard current.sources.map(\.identity) == approved.sources.map(\.identity) else { throw FileDropError.sourceChanged }
  }

  private func perform(_ sources: ArraySlice<FileDropSourceFacts>, destination: URL,
                       approved: FileDropFacts, action: FileDropAction) {
    let remaining = sources.drop { action == .move && $0.sameParent }
    guard let source = remaining.first else { return }
    let sourceURL = source.url
    FileOperations.run(retaining: access, {
      let name = action == .alias && source.sameParent ? String(localized: "\(sourceURL.lastPathComponent) alias", bundle: .module, comment: "The name of a new alias, as Finder names it") : sourceURL.lastPathComponent
      let target = destination.appendingPathComponent(name)
      let targetAttributes = try? FileManager.default.attributesOfItem(atPath: target.path(percentEncoded: false))
      let exists = targetAttributes != nil
      let sourceType = (try? FileManager.default.attributesOfItem(atPath: sourceURL.path(percentEncoded: false))[.type]) as? FileAttributeType
      let targetType = targetAttributes?[.type] as? FileAttributeType
      return (target, exists, action != .alias && sourceType == .typeRegular && targetType == .typeRegular,
              FileDropIdentity.read(targetAttributes), targetAttributes?[.modificationDate] as? Date,
              (targetAttributes?[.size] as? NSNumber)?.uint64Value)
    }) { [self] result in
      switch result {
      case let .success((target, exists, canReplace, targetIdentity, targetModified, targetSize)):
        let choice = exists ? conflictChoice(name: target.lastPathComponent, canReplace: canReplace) : .proceed
        guard choice != .stop else { return }
        if choice == .skip {
          perform(remaining.dropFirst(), destination: destination, approved: approved, action: action)
          return
        }
        FileOperations.run(retaining: access, {
          // A conflict prompt may stay open while files, links, or access change.
          let current = FileDropFacts.read(sources: [sourceURL], destination: destination)
          guard current.canWrite else { throw FileDropError.destinationUnavailable }
          guard current.destinationIdentity == approved.destinationIdentity,
                current.resolvedDestination == approved.resolvedDestination else { throw FileDropError.destinationChanged }
          guard let latest = current.sources.first, latest.canRead else { throw FileDropError.sourceUnavailable }
          guard latest.identity == source.identity else { throw FileDropError.sourceChanged }
          let keys: NSEvent.ModifierFlags = action == .alias ? [.option, .command] : action == .copy ? .option : .command
          guard FileDropPolicy.action(facts: current, allowed: action.operation, modifiers: keys) == action,
                let anchoredDirectory = approved.resolvedDestination else { throw FileDropError.actionChanged }
          let anchoredTarget = anchoredDirectory.appendingPathComponent(target.lastPathComponent)
          let output = choice == .keepBoth
            ? UniqueDestination.url(forFilename: target.lastPathComponent, in: anchoredDirectory) : anchoredTarget
          if action == .alias {
            try FileOperations.createAlias(sourceURL, at: output)
          } else if choice == .replace {
            guard canReplace, let targetIdentity else { throw FileDropError.conflictChanged }
            let attributes = try FileManager.default.attributesOfItem(atPath: output.path(percentEncoded: false))
            guard FileDropIdentity.read(attributes) == targetIdentity,
                  attributes[.modificationDate] as? Date == targetModified,
                  (attributes[.size] as? NSNumber)?.uint64Value == targetSize else { throw FileDropError.conflictChanged }
            try FileOperations.replaceFile(sourceURL, at: output, move: action == .move)
          } else {
            try FileOperations.transfer(sourceURL, to: output, move: action == .move)
          }
          return output
        }) { [self] transfer in
          let output: URL
          switch transfer {
          case let .success(url): output = url
          case let .failure(error):
            showError(error, action.fileAction, sourceURL.lastPathComponent)
            return
          }

          if action == .move {
            FileOperations.didMove(from: sourceURL, to: output)
            FileOperations.didRemove([sourceURL])
          }
          perform(remaining.dropFirst(), destination: destination, approved: approved, action: action)
        }
      case let .failure(error):
        showError(error, action.fileAction, sourceURL.lastPathComponent)
      }
    }
  }

  private func conflictChoice(name: String, canReplace: Bool) -> FileDropConflictChoice {
    if let resolveConflict { return resolveConflict(name, canReplace) }
    let alert = NSAlert()
    alert.messageText = String(localized: "An item named \u{201C}\(name)\u{201D} already exists here.", bundle: .module)
    alert.informativeText = canReplace
      ? String(localized: "Keep both items, skip this item, stop the transfer, or replace the existing file.", bundle: .module)
      : String(localized: "Keep both items, skip this item, or stop the transfer.", bundle: .module)
    alert.addButton(withTitle: String(localized: "Keep Both", bundle: .module))
    alert.addButton(withTitle: String(localized: "Skip", bundle: .module))
    alert.addButton(withTitle: String(localized: "Stop", bundle: .module)).keyEquivalent = "\u{1b}"
    if canReplace { alert.addButton(withTitle: String(localized: "Replace", bundle: .module)) }
    NSApp.activate(ignoringOtherApps: true)
    switch alert.runModal() {
    case .alertFirstButtonReturn: return .keepBoth
    case .alertSecondButtonReturn: return .skip
    case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 3):
      return canReplace ? .replace : .stop
    default: return .stop
    }
  }

  private func draggedFileURLs(from pasteboard: NSPasteboard) -> [URL] {
    // Refuse the whole payload if any item needs an unsupported export or data conversion.
    guard let items = pasteboard.pasteboardItems, !items.isEmpty,
          items.allSatisfy({ $0.types.contains(.fileURL) }) else { return [] }
    let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    guard urls.count == items.count else { return [] }
    return Array(NSOrderedSet(array: urls)) as? [URL] ?? urls
  }
}
