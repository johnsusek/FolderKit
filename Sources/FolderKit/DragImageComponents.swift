import AppKit

/// Builds drag images the way Finder does: the icon and the name as separate
/// components, without the cell's hover or selection chrome behind them.
public enum DragImageComponents {
  /// The name's backdrop, for the icon grid's accent capsule.
  public struct Backdrop {
    public var frame: NSRect
    public var color: NSColor
    public var cornerRadius: CGFloat

    public init(frame: NSRect, color: NSColor, cornerRadius: CGFloat) {
      self.frame = frame
      self.color = color
      self.cornerRadius = cornerRadius
    }
  }

  public static func icon(_ image: NSImage, frame: NSRect) -> NSDraggingImageComponent {
    let component = NSDraggingImageComponent(key: .icon)
    component.frame = frame
    component.contents = NSImage(size: frame.size, flipped: false) { rect in
      image.draw(in: rect)
      return true
    }
    return component
  }

  /// The name drawn into `textFrame`, a text field's frame in the same
  /// coordinate space as `backdrop`. Colors resolve against `appearance`.
  public static func label(
    _ text: String,
    font: NSFont,
    textFrame: NSRect,
    textColor: NSColor,
    alignment: NSTextAlignment,
    lineBreakMode: NSLineBreakMode,
    backdrop: Backdrop? = nil,
    appearance: NSAppearance
  ) -> NSDraggingImageComponent {
    let frame = backdrop.map { $0.frame.union(textFrame) } ?? textFrame
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    paragraph.lineBreakMode = lineBreakMode
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: textColor,
      .paragraphStyle: paragraph,
    ]

    let component = NSDraggingImageComponent(key: .label)
    component.frame = frame
    component.contents = NSImage(size: frame.size, flipped: false) { _ in
      appearance.performAsCurrentDrawingAppearance {
        if let backdrop {
          let rect = backdrop.frame.offsetBy(dx: -frame.minX, dy: -frame.minY)
          backdrop.color.setFill()
          NSBezierPath(roundedRect: rect, xRadius: backdrop.cornerRadius, yRadius: backdrop.cornerRadius).fill()
        }
        // A label's cell insets its text by a couple of points on each side.
        let textRect = textFrame
          .offsetBy(dx: -frame.minX, dy: -frame.minY)
          .insetBy(dx: textFieldTextInset, dy: 0)
        NSAttributedString(string: text, attributes: attributes).draw(
          with: textRect,
          options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        )
      }
      return true
    }
    return component
  }

  private static let textFieldTextInset: CGFloat = 2
}
