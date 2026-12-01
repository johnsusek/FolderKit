import AppKit
import CoreServices
import QuickLookThumbnailing
import UniformTypeIdentifiers

@MainActor
public enum FileThumbnailProvider {
  public static let byteBudget = 64 * 1024 * 1024
  private static let cache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.totalCostLimit = byteBudget
    cache.countLimit = 4096
    return cache
  }()
  nonisolated private static let iconQueue: OperationQueue = {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 2
    queue.qualityOfService = .userInitiated
    return queue
  }()
  /// Finder shows the type's generic icon while a real icon loads. Type
  /// icons come from the local registry, so one per type is kept for reuse.
  private static var placeholderIcons: [String: NSImage] = [:]

  // System icon codes need this API; a UTType lookup returns a document icon.
  private static let aliasBadge = NSWorkspace.shared.icon(
    forFileType: NSFileTypeForHFSTypeCode(OSType(kAliasBadgeIcon)))

  public struct ImagePolicy: Equatable {
    public let usesFileTypeIcon: Bool
    public let loadsThumbnail: Bool
  }

  /// A nil `showsThumbnails` uses the default: previews everywhere except
  /// network volumes. Internal disks always keep previews, even after a folder
  /// moves off an external volume that had a saved choice.
  public static func imagePolicy(for entry: DirectoryEntry, showsThumbnails: Bool?) -> ImagePolicy {
    let choice = entry.isOnExternalVolume ? showsThumbnails : nil
    let iconsOnly = !(choice ?? entry.isOnLocalVolume)
    return ImagePolicy(usesFileTypeIcon: iconsOnly || !entry.isOnLocalVolume
        || (entry.isLink && entry.linkTargetURL == nil)
        || (!entry.isRegularFile && !entry.isDirectory && !entry.isPackage),
      loadsThumbnail: !iconsOnly && entry.canLoadThumbnail)
  }

  /// Cached images are bitmaps, so each is drawn for one appearance. App
  /// icons and folders have separate light and dark artwork.
  public static var currentAppearance: NSAppearance.Name {
    NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
  }

  public static func icon(for entry: DirectoryEntry, size: CGFloat, showsThumbnails: Bool? = nil) -> NSImage {
    let scale = NSScreen.main?.backingScaleFactor ?? 2
    let appearance = currentAppearance
    let other: NSAppearance.Name = appearance == .aqua ? .darkAqua : .aqua
    // Until the new appearance's image loads, the other one beats a placeholder.
    return cache.object(forKey: cacheKey(for: entry, size: size, scale: scale, showsThumbnails: showsThumbnails, appearance: appearance))
      ?? cache.object(forKey: cacheKey(for: entry, size: size, scale: scale, showsThumbnails: showsThumbnails, appearance: other))
      ?? placeholderIcon(for: fileType(of: entry))
  }

  private static func placeholderIcon(for type: UTType) -> NSImage {
    if let icon = placeholderIcons[type.identifier] { return icon }
    let icon = NSWorkspace.shared.icon(for: type)
    placeholderIcons[type.identifier] = icon
    return icon
  }

  nonisolated private static func fileType(of entry: DirectoryEntry) -> UTType {
    entry.isDirectory && !entry.isPackage ? .folder
      : UTType(filenameExtension: entry.browsingURL.pathExtension) ?? .data
  }

  public static func load(for entry: DirectoryEntry, size: CGFloat, scale: CGFloat, showsThumbnails: Bool? = nil) async {
    let appearance = currentAppearance
    let key = cacheKey(for: entry, size: size, scale: scale, showsThumbnails: showsThumbnails, appearance: appearance)
    guard cache.object(forKey: key) == nil, !Task.isCancelled else { return }
    let policy = imagePolicy(for: entry, showsThumbnails: showsThumbnails)
    let type = fileType(of: entry)
    let icon: NSImage? = await withCheckedContinuation { continuation in
      iconQueue.addOperation {
        // Type icons use the local type registry, without opening the remote
        // file or reading its custom icon. Even opt-in network previews use
        // this cheap fallback before Quick Look runs.
        let image = policy.usesFileTypeIcon
          ? NSWorkspace.shared.icon(for: type)
          : NSWorkspace.shared.icon(forFile: entry.browsingURL.path(percentEncoded: false))
        continuation.resume(returning: image)
      }
    }
    guard !Task.isCancelled else { return }
    var image = icon
    if policy.loadsThumbnail {
      let job = ThumbnailJob(url: entry.url, size: size, scale: scale)
      let thumbnail = await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in job.start(continuation) }
      } onCancel: {
        job.cancel()
      }
      if let thumbnail { image = thumbnail }
    }
    guard !Task.isCancelled, let image else { return }
    // App icons include many large representations. Keep only the pixels the
    // cell needs, so a handful of apps cannot evict the whole visible range.
    var rendered: (image: NSImage, cost: Int)?
    (NSAppearance(named: appearance) ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance {
      rendered = renderedImage(image, size: size, scale: scale, isLink: entry.isLink)
    }
    guard let bitmap = rendered else { return }
    cache.setObject(bitmap.image, forKey: key, cost: bitmap.cost)
  }

  private static func renderedImage(_ image: NSImage, size: CGFloat, scale: CGFloat, isLink: Bool) -> (image: NSImage, cost: Int)? {
    let pixels = max(1, Int(ceil(size * scale)))
    guard let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
    let displaySize = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let factor = CGFloat(pixels) / max(1, max(image.size.width, image.size.height))
    let drawSize = NSSize(width: image.size.width * factor, height: image.size.height * factor)
    let drawRect = NSRect(
      x: (CGFloat(pixels) - drawSize.width) / 2,
      y: (CGFloat(pixels) - drawSize.height) / 2,
      width: drawSize.width, height: drawSize.height
    )
    image.draw(in: drawRect, from: .zero, operation: .copy, fraction: 1)
    if isLink {
      let side = max(8 * scale, CGFloat(pixels) * 0.25)
      aliasBadge.draw(in: NSRect(x: 0, y: 0, width: side, height: side),
        from: .zero, operation: .sourceOver, fraction: 1)
    }
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    bitmap.size = displaySize
    let result = NSImage(size: displaySize)
    result.addRepresentation(bitmap)
    return (result, bitmap.bytesPerRow * bitmap.pixelsHigh)
  }

  private static func cacheKey(for entry: DirectoryEntry, size: CGFloat, scale: CGFloat, showsThumbnails: Bool?, appearance: NSAppearance.Name) -> NSString {
    let policy = imagePolicy(for: entry, showsThumbnails: showsThumbnails)
    let pixels = Int(ceil(size * scale))
    if policy.usesFileTypeIcon && !policy.loadsThumbnail {
      // One cached image serves every file of this type on a share.
      let type = entry.isDirectory && !entry.isPackage ? "directory" : "file|" + entry.browsingURL.pathExtension.lowercased()
      return "type|\(type)|\(pixels)|link=\(entry.isLink)|\(appearance.rawValue)" as NSString
    }
    return "\(entry.thumbnailIdentity)|target=\(entry.browsingURL.path(percentEncoded: false))|\(pixels)|\(policy.usesFileTypeIcon)|link=\(entry.isLink)|\(appearance.rawValue)" as NSString
  }
}

/// Serializes starting and cancelling Quick Look, including cancellation before
/// the continuation starts. Quick Look owns the completion once started.
nonisolated private final class ThumbnailJob: @unchecked Sendable {
  private let lock = NSRecursiveLock()
  private let request: QLThumbnailGenerator.Request
  private var cancelled = false
  private var continuation: CheckedContinuation<NSImage?, Never>?

  init(url: URL, size: CGFloat, scale: CGFloat) {
    request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: scale, representationTypes: [.lowQualityThumbnail, .thumbnail])
    request.iconMode = true
  }

  func start(_ continuation: CheckedContinuation<NSImage?, Never>) {
    lock.lock()
    defer { lock.unlock() }
    guard !cancelled else { continuation.resume(returning: nil); return }
    self.continuation = continuation
    QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [self] representation, _ in
      finish(representation?.nsImage)
    }
  }

  private func finish(_ image: NSImage?) {
    let pending = lock.withLock {
      let pending = continuation
      continuation = nil
      return pending
    }
    pending?.resume(returning: image)
  }

  func cancel() {
    let pending = lock.withLock {
      cancelled = true
      let pending = continuation
      continuation = nil
      return pending
    }
    QLThumbnailGenerator.shared.cancel(request)
    pending?.resume(returning: nil)
  }
}
