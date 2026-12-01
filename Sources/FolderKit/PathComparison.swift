import Foundation

extension URL {
  /// The path that removals and anything keyed by path compare: without `.`, `..`,
  /// a trailing slash or the /private that /var, /tmp and /etc link to, so
  /// both spellings of one item agree. Read from the text alone, since the
  /// file system's standardizing spells a path through /private only once
  /// nothing is there.
  public nonisolated var comparablePath: String {
    var path = standardized.path(percentEncoded: false)
    if path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    let linked = ["/var", "/tmp", "/etc"].first { path == "/private" + $0 || path.hasPrefix("/private" + $0 + "/") }
    return linked == nil ? path : String(path.dropFirst("/private".count))
  }

  /// The file system's standardized path, without trailing slashes.
  public nonisolated var standardizedPath: String {
    var path = standardizedFileURL.path(percentEncoded: false)
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    return path
  }
}

extension String {
  /// Whether this path is `folder` or lies inside it.
  public nonisolated func isSameOrInside(_ folder: String) -> Bool {
    folder == "/" || self == folder || hasPrefix(folder + "/")
  }
}
