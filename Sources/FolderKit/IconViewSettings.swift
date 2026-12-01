import AppKit

/// The size of an icon grid's cells, as Finder's View Options set them: icon size, grid spacing and text size.
public struct FolderIconViewSettings: Codable, Equatable {
  public static let `default` = FolderIconViewSettings()
  public static let iconSizeRange: ClosedRange<CGFloat> = 32...256
  /// As Finder's grid spacing: the first quarter opens a second line under
  /// each name, and the rest widens the columns.
  public static let iconSpacingRange: ClosedRange<CGFloat> = 0...100
  public static let textSizeRange: ClosedRange<CGFloat> = 10...16

  public var iconSize: CGFloat
  public var iconSpacing: CGFloat
  public var textSize: CGFloat

  /// Vertical layout of a grid cell: icon, then its name in one or two lines.
  public static let iconTopInset: CGFloat = 8
  public static let iconLabelSpacing: CGFloat = 7
  public static let labelBottomInset: CGFloat = 6

  /// Narrowest a cell gets, so small icons still have room for their names.
  public static let minItemWidth: CGFloat = 64
  /// The spacing at which the second line is fully open.
  private static let secondLineSpacing: CGFloat = 25
  /// How much columns widen past the second line: Finder's 84 to 148 points at 64-point icons.
  private static let columnGrowth: CGFloat = 64

  /// Cells sit side by side with no gap, widening once names have two lines.
  public var itemWidth: CGFloat {
    let growth = max(0, iconSpacing - Self.secondLineSpacing) / (Self.iconSpacingRange.upperBound - Self.secondLineSpacing)
    return max(iconSize + 20, Self.minItemWidth) + (Self.columnGrowth * growth).rounded()
  }

  /// A group's icons sit right under its name until spacing passes the
  /// default, then drop away from it.
  public var groupTopInset: CGFloat { (12 * max(0, iconSpacing - Self.default.iconSpacing) / (Self.iconSpacingRange.upperBound - Self.default.iconSpacing)).rounded() }

  /// Rows grow by a line's height as the second line opens, but a name takes
  /// it only once it fully fits, truncating to one line until then.
  public var labelLineCount: Int { iconSpacing >= Self.secondLineSpacing ? 2 : 1 }
  public var labelHeight: CGFloat { Self.lineHeight(forTextSize: textSize) * CGFloat(labelLineCount) }
  public var secondLineHeight: CGFloat { (Self.lineHeight(forTextSize: textSize) * min(iconSpacing / Self.secondLineSpacing, 1)).rounded() }
  public var itemHeight: CGFloat { Self.iconTopInset + iconSize + Self.iconLabelSpacing + Self.lineHeight(forTextSize: textSize) + secondLineHeight + Self.labelBottomInset }

  public static func lineHeight(forTextSize textSize: CGFloat) -> CGFloat { ceil(NSFont.systemFont(ofSize: textSize).boundingRectForFont.height) }

  public init(iconSize: CGFloat = 64, iconSpacing: CGFloat = 50, textSize: CGFloat = 12) {
    self.iconSize = Self.clamped(iconSize, to: Self.iconSizeRange)
    self.iconSpacing = Self.clamped(iconSpacing, to: Self.iconSpacingRange)
    self.textSize = Self.clamped(textSize, to: Self.textSizeRange)
  }

  enum CodingKeys: String, CodingKey {
    case iconSize, iconSpacing, textSize
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      iconSize: try container.decodeIfPresent(CGFloat.self, forKey: .iconSize) ?? Self.default.iconSize,
      iconSpacing: try container.decodeIfPresent(CGFloat.self, forKey: .iconSpacing) ?? Self.default.iconSpacing,
      textSize: try container.decodeIfPresent(CGFloat.self, forKey: .textSize) ?? Self.default.textSize
    )
  }

  private static func clamped(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
    min(max(value, range.lowerBound), range.upperBound)
  }
}

/// A grid name laid out as Finder does: line 1 breaks at a word (or mid-word
/// when one word is too long), and line 2 holds the rest, truncated in the
/// middle so its start and end both show. With one line, the whole name
/// truncates in the middle.
public enum GridLabelLayout {
  public static func lines(for name: String, font: NSFont, width: CGFloat, lineCount: Int = 2) -> [String] {
    let attributes: [NSAttributedString.Key: Any] = [.font: font]
    func fits(_ text: String) -> Bool { (text as NSString).size(withAttributes: attributes).width <= width }
    guard !fits(name) else { return [name] }
    guard lineCount > 1 else { return [middleTruncated(name, fits: fits)] }

    let storage = NSTextStorage(string: name, attributes: attributes)
    let layoutManager = NSLayoutManager()
    let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layoutManager.addTextContainer(container)
    storage.addLayoutManager(layoutManager)
    var firstLineGlyphs = NSRange()
    layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &firstLineGlyphs)
    let firstLineChars = layoutManager.characterRange(forGlyphRange: firstLineGlyphs, actualGlyphRange: nil)
    let nsName = name as NSString
    let first = nsName.substring(with: firstLineChars).trimmingCharacters(in: .whitespaces)
    let rest = nsName.substring(from: NSMaxRange(firstLineChars)).trimmingCharacters(in: .whitespaces)
    guard !rest.isEmpty else { return [first] }
    return [first, middleTruncated(rest, fits: fits)]
  }

  /// The most of `text` that fits, keeping its start and end around an ellipsis.
  private static func middleTruncated(_ text: String, fits: (String) -> Bool) -> String {
    guard !fits(text) else { return text }
    let characters = Array(text)
    func candidate(keeping count: Int) -> String {
      let tail = count / 2
      return String(characters.prefix(count - tail)) + "\u{2026}" + String(characters.suffix(tail))
    }
    var low = 0, high = characters.count - 1
    while low < high {
      let mid = (low + high + 1) / 2
      if fits(candidate(keeping: mid)) { low = mid } else { high = mid - 1 }
    }
    return candidate(keeping: low)
  }
}

/// How an item draws in a listing.
public enum ListingItemMark {
  case plain
  /// The highlight, with nothing selected: a menu's hover or the grid's
  /// clicked item.
  case highlighted
  case selected
  /// The highlight on an unselected item while others are selected: the
  /// pointer or keyboard position, drawn quieter than the selection.
  case focused

  public var isAccessibilitySelected: Bool { self == .highlighted || self == .selected }
}
