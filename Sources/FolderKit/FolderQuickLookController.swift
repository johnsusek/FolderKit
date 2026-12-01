import AppKit
import Quartz
import QuickLookThumbnailing

/// Previews a file in a popover pointing at its item, as the Dock's folder
/// grid does.
@MainActor
public final class FolderQuickLookController {
  private static let maxSize = CGSize(width: 800, height: 600)
  private static let minSize = CGSize(width: 320, height: 240)

  private let popover = NSPopover()
  private let previewView = QLPreviewView(frame: NSRect(origin: .zero, size: maxSize), style: .normal)!
  public private(set) var previewURL: URL?

  public var isShowing: Bool { popover.isShown }

  public init() {
    previewView.shouldCloseWithWindow = false
    let contentViewController = NSViewController()
    contentViewController.view = previewView
    popover.contentViewController = contentViewController
    popover.contentSize = Self.maxSize
    popover.behavior = .applicationDefined
  }

  isolated deinit {
    popover.close()
    previewView.close()
  }

  public func show(url: URL, relativeTo rect: NSRect, of view: NSView) {
    let isNewItem = url != previewURL
    previewURL = url

    if isNewItem {
      previewView.previewItem = url as NSURL
      Task { await fitContentSize(to: url) }
    }

    if popover.isShown {
      popover.positioningRect = rect
      return
    }

    popover.show(relativeTo: rect, of: view, preferredEdge: .minX)
    // At the level of the window it points from, so a floating panel doesn't cover it.
    previewView.window?.level = view.window?.level ?? .normal
    // Showing makes the popover key, which would leave the window it points
    // from without the keyboard, and without a key window at all once the
    // popover closes.
    view.window?.makeKey()
  }

  public func close() {
    previewURL = nil
    popover.close()
  }

  /// Sizes the popover to the file's shape, read from its thumbnail.
  private func fitContentSize(to url: URL) async {
    let scale = NSScreen.main?.backingScaleFactor ?? 2
    let request = QLThumbnailGenerator.Request(fileAt: url, size: Self.maxSize, scale: scale, representationTypes: .thumbnail)
    let size = (try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request))?.nsImage.size ?? Self.maxSize
    guard previewURL == url else { return }
    popover.contentSize = CGSize(width: max(size.width, Self.minSize.width), height: max(size.height, Self.minSize.height))
  }
}
