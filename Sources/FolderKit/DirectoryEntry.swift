import AppKit
import CoreServices
import Quartz

// MARK: - Directory Entry Model

/// A single item (file or folder) within a directory listing.
public nonisolated struct DirectoryEntry: Sendable {
  public let url: URL
  public let name: String
  public let isDirectory: Bool
  public let isPackage: Bool
  public let modificationDate: Date?
  public let creationDate: Date?
  public let addedDate: Date?
  public let size: Int?
  public let kind: String?
  public var isOnLocalVolume: Bool = true
  public var isOnExternalVolume: Bool = false

  public var isRegularFile: Bool = false
  public var isSymbolicLink: Bool = false
  public var isAliasFile: Bool = false
  /// Drawn dimmed, as Finder draws hidden items.
  public var isHidden: Bool = false
  /// File actions retain `url`; only navigation follows a link's target.
  public var linkTargetURL: URL? = nil
  public var isLink: Bool { isSymbolicLink || isAliasFile }
  public var browsingURL: URL { linkTargetURL ?? url }

  public init(
    url: URL, name: String, isDirectory: Bool, isPackage: Bool,
    modificationDate: Date?, creationDate: Date?, addedDate: Date?, size: Int?, kind: String?,
    isOnLocalVolume: Bool = true, isOnExternalVolume: Bool = false,
    isRegularFile: Bool = false, isSymbolicLink: Bool = false, isAliasFile: Bool = false,
    isHidden: Bool = false, linkTargetURL: URL? = nil
  ) {
    self.url = url
    self.name = name
    self.isDirectory = isDirectory
    self.isPackage = isPackage
    self.modificationDate = modificationDate
    self.creationDate = creationDate
    self.addedDate = addedDate
    self.size = size
    self.kind = kind
    self.isOnLocalVolume = isOnLocalVolume
    self.isOnExternalVolume = isOnExternalVolume
    self.isRegularFile = isRegularFile
    self.isSymbolicLink = isSymbolicLink
    self.isAliasFile = isAliasFile
    self.isHidden = isHidden
    self.linkTargetURL = linkTargetURL
  }

  /// Whether this entry opens as a folder: a directory that isn't a package.
  public var isCascadable: Bool { isDirectory && !isPackage }
  /// What VoiceOver calls the item in place of a generic role.
  public var accessibilityKind: String { kind ?? (isDirectory ? String(localized: "Folder", bundle: .module) : String(localized: "Document", bundle: .module)) }
  public var canLoadThumbnail: Bool { isRegularFile && !isDirectory && !isPackage && !isLink }
  public var thumbnailIdentity: String {
    let path = url.standardized.path(percentEncoded: false)
    let modified = modificationDate?.timeIntervalSinceReferenceDate ?? 0
    return "\(path)|\(modified)|\(size ?? -1)"
  }

  /// Images live in a separate cache; records compare only file metadata.
  public func isVisuallyEqual(to other: DirectoryEntry) -> Bool {
    url == other.url
      && name == other.name
      && isDirectory == other.isDirectory
      && isPackage == other.isPackage
      && isRegularFile == other.isRegularFile
      && isSymbolicLink == other.isSymbolicLink
      && isAliasFile == other.isAliasFile
      && isHidden == other.isHidden
      && linkTargetURL == other.linkTargetURL
      && modificationDate == other.modificationDate
      && creationDate == other.creationDate
      && addedDate == other.addedDate
      && size == other.size
      && kind == other.kind
      && isOnLocalVolume == other.isOnLocalVolume
      && isOnExternalVolume == other.isOnExternalVolume
  }

  static let resourceKeys: [URLResourceKey] = [
    .isDirectoryKey, .isPackageKey, .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .isHiddenKey, .localizedNameKey,
    .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey,
    .totalFileAllocatedSizeKey, .fileSizeKey,
    .localizedTypeDescriptionKey, .volumeIsLocalKey, .volumeIsInternalKey,
  ]

  /// Keep the row even if one metadata field is unavailable. Reads run on a worker.
  public static func make(
    from itemURL: URL,
    readValues: (URL, Set<URLResourceKey>) throws -> URLResourceValues = {
      try $0.resourceValues(forKeys: $1)
    }
  ) -> DirectoryEntry? {
    let values = try? readValues(itemURL, Set(resourceKeys))
    func value<T>(_ key: URLResourceKey, _ field: (URLResourceValues) -> T?) -> T? {
      if let values { return field(values) }
      return (try? readValues(itemURL, [key])).flatMap(field)
    }
    let symlink = value(.isSymbolicLinkKey, { $0.isSymbolicLink }) ?? false
    let alias = value(.isAliasFileKey, { $0.isAliasFile }) ?? false
    let target = (symlink || alias) ? resolvedLinkTarget(itemURL) : nil
    let targetValues = target.flatMap { try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) }
    let isDir = (symlink || alias) ? targetValues?.isDirectory == true
      : value(.isDirectoryKey, { $0.isDirectory }) == true
    let isPkg = (symlink || alias) ? targetValues?.isPackage == true
      : value(.isPackageKey, { $0.isPackage }) == true
    let displayName = value(.localizedNameKey, { $0.localizedName }) ?? itemURL.lastPathComponent
    let name = (isPkg && !symlink && !alias && itemURL.pathExtension == "app")
      ? itemURL.deletingPathExtension().lastPathComponent : displayName
    let isLocal = value(.volumeIsLocalKey, { $0.volumeIsLocal })
    let isInternal = value(.volumeIsInternalKey, { $0.volumeIsInternal })

    return DirectoryEntry(
      url: itemURL, name: name, isDirectory: isDir, isPackage: isPkg,
      modificationDate: value(.contentModificationDateKey, { $0.contentModificationDate }),
      creationDate: value(.creationDateKey, { $0.creationDate }),
      addedDate: value(.addedToDirectoryDateKey, { $0.addedToDirectoryDate }),
      size: value(.totalFileAllocatedSizeKey, { $0.totalFileAllocatedSize })
        ?? value(.fileSizeKey, { $0.fileSize }),
      kind: value(.localizedTypeDescriptionKey, { $0.localizedTypeDescription }),
      isOnLocalVolume: isLocal == true,
      isOnExternalVolume: isLocal != true || isInternal != true,
      isRegularFile: value(.isRegularFileKey, { $0.isRegularFile }) == true,
      isSymbolicLink: symlink, isAliasFile: alias,
      isHidden: value(.isHiddenKey, { $0.isHidden }) == true, linkTargetURL: target
    )
  }

  /// Do not show sign-in prompts or mount disks while listing a folder.
  private static func resolvedLinkTarget(_ url: URL) -> URL? {
    var current = url
    var seen = Set<URL>()
    for _ in 0..<32 {
      guard seen.insert(current.standardizedFileURL).inserted,
            let flags = try? current.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey])
      else { return nil }
      if flags.isSymbolicLink == true {
        let resolved = current.resolvingSymlinksInPath()
        guard resolved != current else { return nil }
        current = resolved
      } else if flags.isAliasFile == true {
        guard let resolved = try? URL(resolvingAliasFileAt: current, options: [.withoutUI, .withoutMounting])
        else { return nil }
        current = resolved
      } else {
        return FileManager.default.fileExists(atPath: current.path(percentEncoded: false)) ? current : nil
      }
    }
    return nil
  }

  /// Sort the full record set using the chosen order. The manual order is
  /// the one saved for `directory`; without one it falls back to names.
  public static func sorted(
    _ entries: [DirectoryEntry],
    order: ListingOrder,
    directory: URL? = nil,
    isCancelled: () -> Bool = { false }
  ) -> [DirectoryEntry] {
    let sortOrder = order.sortOrder
    let sortDirection = sortOrder.usesDirection ? order.sortDirection : .ascending
    let foldersFirst = order.foldersFirst && sortOrder.usesDirection
    var manualRanks: [String: Int] = [:]
    if sortOrder == .manual, let directory {
      for (rank, name) in ManualSortOrder.names(in: directory).enumerated() where manualRanks[name] == nil {
        manualRanks[name] = rank
      }
    }
    // Only looked up for this sort: it's a Spotlight attribute, not a URL resource value.
    var lastOpenedDates: [URL: Date] = [:]
    if sortOrder == .dateLastOpened {
      for entry in entries {
        guard !isCancelled() else { return [] }
        lastOpenedDates[entry.url] = lastOpenedDate(of: entry.url)
      }
    }

    let sorted = try? entries.sorted { leftEntry, rightEntry in
      if isCancelled() { throw CancellationError() }
      if foldersFirst, leftEntry.isCascadable != rightEntry.isCascadable { return leftEntry.isCascadable }

      let comparison: ComparisonResult
      switch sortOrder {
      case .name:
        comparison = leftEntry.name.localizedCaseInsensitiveCompare(rightEntry.name)
      case .dateModified:
        comparison = compare(leftEntry.modificationDate, rightEntry.modificationDate, direction: sortDirection)
      case .dateCreated:
        comparison = compare(leftEntry.creationDate, rightEntry.creationDate, direction: sortDirection)
      case .dateAdded:
        comparison = compare(leftEntry.addedDate, rightEntry.addedDate, direction: sortDirection)
      case .dateLastOpened:
        comparison = compare(lastOpenedDates[leftEntry.url] ?? nil, lastOpenedDates[rightEntry.url] ?? nil, direction: sortDirection)
      case .size:
        comparison = compare(leftEntry.size, rightEntry.size, direction: sortDirection)
      case .kind:
        comparison = (leftEntry.kind ?? "").localizedCaseInsensitiveCompare(rightEntry.kind ?? "")
      case .manual:
        // Items not placed yet follow the arranged ones, oldest added first,
        // so a new file lands at the end.
        let leftRank = manualRanks[leftEntry.url.lastPathComponent]
        let rightRank = manualRanks[rightEntry.url.lastPathComponent]
        comparison = leftRank == nil && rightRank == nil
          ? compare(leftEntry.addedDate, rightEntry.addedDate, direction: sortDirection)
          : compare(leftRank, rightRank, direction: sortDirection)
      }

      if comparison != .orderedSame {
        return sortDirection == .ascending ? comparison == .orderedAscending : comparison == .orderedDescending
      }

      return leftEntry.name.localizedCaseInsensitiveCompare(rightEntry.name) == .orderedAscending
    }

    return sorted ?? []
  }

  /// Finder's "Date Last Opened" (`kMDItemLastUsedDate`); nil if never opened
  /// or not indexed by Spotlight.
  public static func lastOpenedDate(of url: URL) -> Date? {
    guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
    return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
  }

  /// Orders two values before `direction` is applied. A missing value goes
  /// last in either direction, as in Finder, so never-opened files don't lead
  /// a newest-first list.
  private static func compare<Value: Comparable>(
    _ leftValue: Value?,
    _ rightValue: Value?,
    direction: FileSortDirection
  ) -> ComparisonResult {
    switch (leftValue, rightValue) {
    case let (leftValue?, rightValue?):
      if leftValue < rightValue { return .orderedAscending }
      if leftValue > rightValue { return .orderedDescending }
      return .orderedSame
    case (nil, nil):
      return .orderedSame
    case (nil, _?):
      return direction == .ascending ? .orderedDescending : .orderedAscending
    case (_?, nil):
      return direction == .ascending ? .orderedAscending : .orderedDescending
    }
  }

  /// Enumerate a directory's contents in `order`. Skips hidden files unless
  /// `showsHiddenFiles`, and checks cancellation between records.
  ///
  /// Built-in macOS apps physically live in `/System/Applications`, not
  /// `/Applications`. Finder presents a merged view, so when the user points an
  /// item at `/Applications` (or opens the `Utilities` folder) we enumerate the
  /// system roots too and merge the results. Duplicate files dedupe by resolved
  /// path; a folder that exists in both roots (e.g. `Utilities`) collapses to a
  /// single entry, preferring the `/System/Applications` copy so it keeps the
  /// correct system icon.
  public static func enumerate(
    directory url: URL,
    order: ListingOrder,
    showsHiddenFiles: Bool = false,
    isCancelled: () -> Bool = { false }
  ) -> [DirectoryEntry] {
    let fileManager = FileManager.default
    let roots = enumerationRoots(for: url)
    let merging = roots.count > 1
    let isICloudDrive = isICloudDriveRoot(url)
    var options: FileManager.DirectoryEnumerationOptions = [.skipsSubdirectoryDescendants, .skipsPackageDescendants]
    if !showsHiddenFiles { options.insert(.skipsHiddenFiles) }

    var seenPaths = Set<String>()
    var dirIndexByName: [String: Int] = [:]
    var entries: [DirectoryEntry] = []
    for root in roots {
      guard !isCancelled(), let contents = fileManager.enumerator(
        at: root, includingPropertiesForKeys: resourceKeys, options: options
      ) else { continue }
      for case let itemURL as URL in contents {
        guard !isCancelled() else { return [] }
        // Shown hidden, these links would repeat the extras' folders below.
        if isICloudDrive, iCloudDriveLinkNames.contains(itemURL.lastPathComponent),
           (try? itemURL.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
        if merging {
          guard seenPaths.insert(itemURL.resolvingSymlinksInPath().standardizedFileURL.path).inserted else { continue }
        }
        guard let entry = make(from: itemURL) else { continue }
        if merging && entry.isCascadable {
          // A folder present in more than one root is the same folder
          // conceptually (Finder unifies them). Keep one entry, preferring the
          // /System/Applications copy for its proper icon.
          let key = entry.name.lowercased()
          if let existing = dirIndexByName[key] {
            if entry.url.path.hasPrefix("/System/") { entries[existing] = entry }
            continue
          }
          dirIndexByName[key] = entries.count
        }
        entries.append(entry)
      }
    }

    if isICloudDrive {
      entries += iCloudDriveExtras(for: url)
    }

    guard !isCancelled() else { return [] }
    return sorted(entries, order: order, directory: url, isCancelled: isCancelled)
  }

  /// Whether `url` is the iCloud Drive folder, `~/Library/Mobile Documents/com~apple~CloudDocs`.
  public static func isICloudDriveRoot(_ url: URL) -> Bool {
    let standardized = url.standardizedFileURL
    return standardized.lastPathComponent == "com~apple~CloudDocs"
      && standardized.deletingLastPathComponent().lastPathComponent == "Mobile Documents"
  }

  /// Hidden links in iCloud Drive to the Desktop and Documents folders.
  private static let iCloudDriveLinkNames = ["Desktop", "Documents"]

  /// The entries Finder adds to iCloud Drive that aren't plain children of its
  /// folder: each app's public iCloud folder, which lives beside it in
  /// `Mobile Documents` (iCloud flags the private ones hidden), and the
  /// Desktop and Documents links, which carry the hidden flag inside it.
  /// App folders need the Home folder grant; without it they're unreadable and
  /// simply don't appear.
  private static func iCloudDriveExtras(for url: URL) -> [DirectoryEntry] {
    let fileManager = FileManager.default
    var extras: [DirectoryEntry] = []

    let mobileDocuments = url.standardizedFileURL.deletingLastPathComponent()
    let containers = (try? fileManager.contentsOfDirectory(
      at: mobileDocuments, includingPropertiesForKeys: [.isHiddenKey, .isDirectoryKey],
      options: [.skipsHiddenFiles]
    )) ?? []
    for container in containers where !isICloudDriveRoot(container) {
      let documents = container.appendingPathComponent("Documents", isDirectory: true)
      guard (try? documents.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
            let entry = make(from: documents)
      else { continue }
      // macOS localizes an app container's Documents folder to the app's name.
      extras.append(entry)
    }

    for name in iCloudDriveLinkNames {
      let link = url.appendingPathComponent(name)
      guard (try? link.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true,
            let entry = make(from: link.resolvingSymlinksInPath()),
            entry.isCascadable
      else { continue }
      extras.append(entry)
    }
    return extras
  }

  /// The on-disk roots to enumerate for a given directory. `/Applications` and
  /// its `Utilities` subfolder fan out to the system locations Finder
  /// transparently merges in; everything else enumerates only itself.
  private static func enumerationRoots(for url: URL) -> [URL] {
    switch url.standardizedFileURL.path {
    case "/Applications":
      return [url, URL(fileURLWithPath: "/System/Applications")]
    case "/Applications/Utilities", "/System/Applications/Utilities":
      return [
        URL(fileURLWithPath: "/Applications/Utilities"),
        URL(fileURLWithPath: "/System/Applications/Utilities"),
      ]
    default:
      return [url]
    }
  }
}
