import Foundation

public nonisolated enum FileSortOrder: String, Codable, CaseIterable, Equatable, Sendable {
  case name, dateModified, dateCreated, dateAdded, dateLastOpened, size, kind
  /// The order the user dragged items into, kept per folder.
  case manual

  public var label: String {
    switch self {
    case .name: return String(localized: "Name", bundle: .module)
    case .dateModified: return String(localized: "Date Modified", bundle: .module)
    case .dateCreated: return String(localized: "Date Created", bundle: .module)
    case .dateAdded: return String(localized: "Date Added", bundle: .module)
    case .dateLastOpened: return String(localized: "Date Last Opened", bundle: .module)
    case .size: return String(localized: "Size", bundle: .module)
    case .kind: return String(localized: "Kind", bundle: .module)
    case .manual: return String(localized: "Manual", bundle: .module)
    }
  }

  /// A dragged order has no direction and keeps folders where they were put.
  public var usesDirection: Bool { self != .manual }

  public var defaultDirection: FileSortDirection {
    switch self {
    case .name, .kind, .manual: .ascending
    case .dateModified, .dateCreated, .dateAdded, .dateLastOpened, .size: .descending
    }
  }
}

public nonisolated enum FileSortDirection: String, Codable, CaseIterable, Equatable, Sendable {
  case ascending, descending

  public var label: String {
    switch self {
    case .ascending: return String(localized: "Ascending", bundle: .module)
    case .descending: return String(localized: "Descending", bundle: .module)
    }
  }
}

/// How a listing orders its entries.
public nonisolated struct ListingOrder: Equatable, Sendable {
  public var sortOrder: FileSortOrder
  public var sortDirection: FileSortDirection
  /// Folders lead, except in the Manual order.
  public var foldersFirst: Bool

  public init(sortOrder: FileSortOrder = .name, sortDirection: FileSortDirection = .ascending, foldersFirst: Bool = true) {
    self.sortOrder = sortOrder
    self.sortDirection = sortDirection
    self.foldersFirst = foldersFirst
  }
}
