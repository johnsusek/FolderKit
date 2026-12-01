import Foundation

/// A file action an alert says couldn't be done. Its titles are whole
/// sentences per language, as word order around the name varies.
public nonisolated enum FileAction: Sendable {
  case open, rename, moveToTrash, duplicate, compress, createFolder, move, copy, makeAlias

  public func failureTitle(names: [String]) -> String {
    let names = names.filter { !$0.isEmpty }
    let name = names.first ?? ""
    let count = names.count

    switch (self, count) {
    case (.open, 0): return String(localized: "Couldn't open.", bundle: .module)
    case (.open, 1): return String(localized: "Couldn't open \"\(name)\".", bundle: .module)
    case (.open, _): return String(localized: "Couldn't open \(count) items.", bundle: .module)
    case (.rename, 0): return String(localized: "Couldn't rename.", bundle: .module)
    case (.rename, 1): return String(localized: "Couldn't rename \"\(name)\".", bundle: .module)
    case (.rename, _): return String(localized: "Couldn't rename \(count) items.", bundle: .module)
    case (.moveToTrash, 0): return String(localized: "Couldn't move to Trash.", bundle: .module)
    case (.moveToTrash, 1): return String(localized: "Couldn't move to Trash \"\(name)\".", bundle: .module)
    case (.moveToTrash, _): return String(localized: "Couldn't move to Trash \(count) items.", bundle: .module)
    case (.duplicate, 0): return String(localized: "Couldn't duplicate.", bundle: .module)
    case (.duplicate, 1): return String(localized: "Couldn't duplicate \"\(name)\".", bundle: .module)
    case (.duplicate, _): return String(localized: "Couldn't duplicate \(count) items.", bundle: .module)
    case (.compress, 0): return String(localized: "Couldn't compress.", bundle: .module)
    case (.compress, 1): return String(localized: "Couldn't compress \"\(name)\".", bundle: .module)
    case (.compress, _): return String(localized: "Couldn't compress \(count) items.", bundle: .module)
    case (.createFolder, _): return String(localized: "Couldn't create a folder.", bundle: .module)
    case (.move, 0): return String(localized: "Couldn't move.", bundle: .module)
    case (.move, 1): return String(localized: "Couldn't move \"\(name)\".", bundle: .module)
    case (.move, _): return String(localized: "Couldn't move \(count) items.", bundle: .module)
    case (.copy, 0): return String(localized: "Couldn't copy.", bundle: .module)
    case (.copy, 1): return String(localized: "Couldn't copy \"\(name)\".", bundle: .module)
    case (.copy, _): return String(localized: "Couldn't copy \(count) items.", bundle: .module)
    case (.makeAlias, 0): return String(localized: "Couldn't make an alias of.", bundle: .module)
    case (.makeAlias, 1): return String(localized: "Couldn't make an alias of \"\(name)\".", bundle: .module)
    case (.makeAlias, _): return String(localized: "Couldn't make an alias of \(count) items.", bundle: .module)
    }
  }
}
