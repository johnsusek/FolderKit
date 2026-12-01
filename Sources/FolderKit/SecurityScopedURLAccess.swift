import Foundation

public nonisolated final class SecurityScopedURLAccess: Sendable {
  public let url: URL
  private let didStartAccessing: Bool
  public let renewedBookmarkData: Data?
  public let needsReselection: Bool
  private let stopAccess: @Sendable (URL) -> Void

  /// Whether this instance holds an active security scope.
  public var isAccessing: Bool { didStartAccessing }

  public init(url: URL) {
    self.url = url
    didStartAccessing = url.startAccessingSecurityScopedResource()
    renewedBookmarkData = nil
    needsReselection = false
    stopAccess = { $0.stopAccessingSecurityScopedResource() }
  }

  public init(
    bookmarkData: Data?, fallbackURL: URL,
    resolve: (Data) throws -> (URL, Bool) = SecurityScopedURLAccess.resolveBookmark,
    start: (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
    renew: (URL) -> Data? = SecurityScopedURLAccess.bookmarkData,
    stop: @escaping @Sendable (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
  ) {
    stopAccess = stop
    guard let bookmarkData else {
      url = fallbackURL
      didStartAccessing = start(fallbackURL)
      renewedBookmarkData = nil
      needsReselection = false // Legacy paths may already be readable.
      return
    }
    guard let (resolved, stale) = try? resolve(bookmarkData) else {
      url = fallbackURL
      didStartAccessing = false
      renewedBookmarkData = nil
      needsReselection = true
      return
    }
    url = resolved
    didStartAccessing = start(resolved)
    renewedBookmarkData = stale && didStartAccessing ? renew(resolved) : nil
    needsReselection = !didStartAccessing || (stale && renewedBookmarkData == nil)
  }

  deinit {
    if didStartAccessing {
      stopAccess(url)
    }
  }

  public static func bookmarkData(for url: URL) -> Data? {
    try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
  }

  /// Bookmark resolution can mount a network volume and wait for the server.
  /// Keep the whole grant lifecycle off the UI thread, including stale renewal.
  public static func restoreInBackground(
    bookmarkData: Data?, fallbackURL: URL,
    restore: @escaping @Sendable (Data?, URL) -> SecurityScopedURLAccess = {
      SecurityScopedURLAccess(bookmarkData: $0, fallbackURL: $1)
    }
  ) async -> SecurityScopedURLAccess {
    await Task.detached(priority: .userInitiated) {
      restore(bookmarkData, fallbackURL)
    }.value
  }

  public static func resolveBookmark(_ data: Data) throws -> (URL, Bool) {
    var isStale = false
    let url = try URL(
      resolvingBookmarkData: data,
      options: [.withSecurityScope, .withoutUI],
      relativeTo: nil,
      bookmarkDataIsStale: &isStale
    )
    return (url, isStale)
  }

}
