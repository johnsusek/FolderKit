import AppKit

/// Finder's spring-loading setting (System Settings > Accessibility > Pointer
/// Control). Nil means the user turned spring-loading off.
public enum SpringLoading {
  public static var delay: TimeInterval? {
    let defaults = UserDefaults.standard
    guard defaults.object(forKey: "com.apple.springing.enabled") as? Bool ?? true else { return nil }
    return defaults.object(forKey: "com.apple.springing.delay") as? Double ?? 0.5
  }
}

/// The order items were dragged into for the Manual sort, saved per folder
/// by file name so it survives relaunches. Only names present at the last
/// rearrangement are kept.
public nonisolated enum ManualSortOrder {
  private static let defaultsKey = "manualSortOrders"

  public static func names(in directory: URL) -> [String] {
    orders()[key(for: directory)] ?? []
  }

  public static func setNames(_ names: [String], in directory: URL) {
    var orders = orders()
    orders[key(for: directory)] = names
    UserDefaults.standard.set(orders, forKey: defaultsKey)
  }

  /// Keeps a renamed item in its place.
  public static func rename(_ oldName: String, to newName: String, in directory: URL) {
    var names = names(in: directory)
    guard let index = names.firstIndex(of: oldName) else { return }
    names[index] = newName
    setNames(names, in: directory)
  }

  private static func orders() -> [String: [String]] {
    UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String]] ?? [:]
  }

  private static func key(for directory: URL) -> String {
    directory.standardizedFileURL.path
  }
}
