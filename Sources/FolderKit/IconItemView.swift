import AppKit

/// How a grid cell shows the highlighted item.
public enum FolderGridSelectionStyle {
  /// The Dock's grid: the highlighted item's icon darkens.
  case grid
  /// Finder's icon view: a gray backdrop behind the icon and the accent color
  /// behind the name.
  case icon
}

/// An icon grid's cell as Finder draws one: the icon, fitted in a square, over
/// its name in one or two lines. Its owner sets its accessibility.
public final class FolderIconItemView: NSView {
  private let iconBackdrop = RoundedFillView()
  private let labelBackdrop = RoundedFillView()
  private let iconImageView = NSImageView()
  private let nameLabel = MenuLabel(labelWithString: "")
  private let loadingIndicator = NSProgressIndicator()
  public private(set) var renameField: NSTextField?
  private var renameDelegate: RenameDelegate?
  private var iconWidthConstraint: NSLayoutConstraint?
  private var iconHeightConstraint: NSLayoutConstraint?
  private var nameLabelHeightConstraint: NSLayoutConstraint?
  private var iconBackdropConstraints: [NSLayoutConstraint] = []
  private var selectionStyle = FolderGridSelectionStyle.grid
  /// The icon at its display size, and its darkened copy once the grid has
  /// highlighted it.
  private var icon: NSImage?
  private var symbol: NSImage?
  private var nameLines = ""
  private var darkenedIcon: NSImage?
  private var isDisabled = false

  /// Finder's icon backdrop clears the icon by a sliver (3 points at 64).
  private static let iconBackdropPaddingRatio: CGFloat = 0.05
  private static let iconBackdropMinPadding: CGFloat = 3
  /// Its corners round by about a tenth of the icon size (6 points at 64).
  private static let iconBackdropCornerRatio: CGFloat = 0.1
  private static let iconBackdropMinCornerRadius: CGFloat = 4
  /// The icon backdrop is a translucent gray wash rather than Finder's opaque
  /// gray, so it sits on the panel's material instead of reading as a flat slab.
  private static let iconBackdropFillAlpha: CGFloat = 0.12
  /// How much the grid darkens the highlighted item's icon.
  private static let gridHighlightDarkening: CGFloat = 0.3
  /// Horizontal room the name's accent backdrop adds on each side of the text.
  private static let labelBackdropPadding: CGFloat = 4
  private static let labelBackdropCornerRadius: CGFloat = 5
  /// Side inset keeping the name (and its backdrop) inside the cell.
  private static let labelSideInset: CGFloat = 5
  /// Room a label's cell leaves on each side of its text.
  private static let labelTextPadding: CGFloat = 2
  /// How opaque a dimmed item draws, about as Finder dims hidden files.
  private static let dimmedAlpha: CGFloat = 0.5

  public static func labelLines(for name: String, settings: FolderIconViewSettings, leading: CGFloat = 0) -> [String] {
    let width = settings.itemWidth - labelSideInset * 2 - labelTextPadding * 2 - leading
    return GridLabelLayout.lines(for: name, font: .systemFont(ofSize: settings.textSize), width: width, lineCount: settings.labelLineCount)
  }

  /// The highlight is set by a click or the keyboard.
  public var mark = ListingItemMark.plain {
    didSet {
      updateHighlight()
      setAccessibilitySelected(mark.isAccessibilitySelected)
    }
  }

  /// Whether a selected name draws on the accent color, as in the key listing, or on gray.
  public var isEmphasized = true {
    didSet { if isEmphasized != oldValue { updateHighlight() } }
  }

  override public init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    iconBackdrop.fillColor = .labelColor.withAlphaComponent(Self.iconBackdropFillAlpha)
    iconBackdrop.isHidden = true
    iconBackdrop.translatesAutoresizingMaskIntoConstraints = false
    addSubview(iconBackdrop)

    labelBackdrop.cornerRadius = Self.labelBackdropCornerRadius
    labelBackdrop.isHidden = true
    labelBackdrop.translatesAutoresizingMaskIntoConstraints = false
    addSubview(labelBackdrop)

    iconImageView.imageScaling = .scaleProportionallyUpOrDown
    // An image view registers for file and image drags and refuses them when
    // not editable, which would hide the icon from the listing's drop target.
    iconImageView.unregisterDraggedTypes()
    iconImageView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(iconImageView)

    // A wrapping label holding GridLabelLayout's one or two lines, so its
    // intrinsic height fits them and the icon grid's accent backdrop does
    // too, as Finder's does.
    nameLabel.alignment = .center
    nameLabel.font = .systemFont(ofSize: 12)
    nameLabel.usesSingleLineMode = false
    nameLabel.cell?.wraps = true
    nameLabel.lineBreakMode = .byWordWrapping
    nameLabel.maximumNumberOfLines = 2
    nameLabel.cell?.truncatesLastVisibleLine = true
    nameLabel.translatesAutoresizingMaskIntoConstraints = false
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    addSubview(nameLabel)

    loadingIndicator.style = .spinning
    loadingIndicator.controlSize = .small
    loadingIndicator.isDisplayedWhenStopped = false
    loadingIndicator.isHidden = true
    loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
    addSubview(loadingIndicator)

    let imageSize = FolderIconViewSettings.default.iconSize
    let widthConstraint = iconImageView.widthAnchor.constraint(equalToConstant: imageSize)
    let heightConstraint = iconImageView.heightAnchor.constraint(equalToConstant: imageSize)
    let labelHeightConstraint = nameLabel.heightAnchor.constraint(lessThanOrEqualToConstant: FolderIconViewSettings.default.labelHeight)
    iconWidthConstraint = widthConstraint
    iconHeightConstraint = heightConstraint
    nameLabelHeightConstraint = labelHeightConstraint
    let backdropPadding = Self.iconBackdropPadding(forIconSize: imageSize)
    iconBackdropConstraints = [
      iconBackdrop.leadingAnchor.constraint(equalTo: iconImageView.leadingAnchor, constant: -backdropPadding),
      iconBackdrop.trailingAnchor.constraint(equalTo: iconImageView.trailingAnchor, constant: backdropPadding),
      iconBackdrop.topAnchor.constraint(equalTo: iconImageView.topAnchor, constant: -backdropPadding),
      iconBackdrop.bottomAnchor.constraint(equalTo: iconImageView.bottomAnchor, constant: backdropPadding),
    ]

    NSLayoutConstraint.activate(iconBackdropConstraints + [
      iconImageView.topAnchor.constraint(equalTo: topAnchor, constant: FolderIconViewSettings.iconTopInset),
      iconImageView.centerXAnchor.constraint(equalTo: centerXAnchor),
      widthConstraint,
      heightConstraint,

      nameLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
      nameLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Self.labelSideInset),
      nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Self.labelSideInset),
      nameLabel.topAnchor.constraint(equalTo: iconImageView.bottomAnchor, constant: FolderIconViewSettings.iconLabelSpacing),
      labelHeightConstraint,
      nameLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -FolderIconViewSettings.labelBottomInset),

      labelBackdrop.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor, constant: -Self.labelBackdropPadding),
      labelBackdrop.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: Self.labelBackdropPadding),
      labelBackdrop.topAnchor.constraint(equalTo: nameLabel.topAnchor),
      labelBackdrop.bottomAnchor.constraint(equalTo: nameLabel.bottomAnchor),

      loadingIndicator.centerXAnchor.constraint(equalTo: centerXAnchor),
      loadingIndicator.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) { fatalError() }

  override public func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    nameLabel.syncAppearance()
  }

  /// The item speaks for its icon and name; only a rename field stands on its own.
  override public func accessibilityChildren() -> [Any]? {
    renameField.flatMap { $0.isHidden ? nil : [$0] } ?? []
  }

  public func configure(
    name: String,
    icon: NSImage?,
    iconViewSettings: FolderIconViewSettings,
    selectionStyle: FolderGridSelectionStyle,
    symbol: NSImage? = nil,
    isDisabled: Bool = false,
    isDimmed: Bool = false
  ) {
    if renameField?.isHidden == false { endRename() }
    self.selectionStyle = selectionStyle
    self.isDisabled = isDisabled
    iconWidthConstraint?.constant = iconViewSettings.iconSize
    iconHeightConstraint?.constant = iconViewSettings.iconSize
    nameLabelHeightConstraint?.constant = iconViewSettings.labelHeight
    let backdropPadding = Self.iconBackdropPadding(forIconSize: iconViewSettings.iconSize)
    for constraint in iconBackdropConstraints {
      constraint.constant = constraint.constant < 0 ? -backdropPadding : backdropPadding
    }
    iconBackdrop.cornerRadius = Self.iconBackdropCornerRadius(forIconSize: iconViewSettings.iconSize)
    nameLabel.font = .systemFont(ofSize: iconViewSettings.textSize)
    nameLabel.preferredMaxLayoutWidth = iconViewSettings.itemWidth - Self.labelSideInset * 2
    nameLabel.isHidden = false
    self.symbol = symbol?.withSymbolConfiguration(.init(pointSize: iconViewSettings.textSize * 0.85, weight: .medium))
    let space = (" " as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: iconViewSettings.textSize)]).width
    let leading = self.symbol.map { $0.size.width + space } ?? 0
    nameLines = Self.labelLines(for: name, settings: iconViewSettings, leading: leading).joined(separator: "\n")
    self.icon = Self.fitted(icon, in: iconViewSettings.iconSize)
    darkenedIcon = nil
    iconImageView.isHidden = icon == nil
    iconImageView.alphaValue = isDimmed ? Self.dimmedAlpha : 1
    nameLabel.alphaValue = iconImageView.alphaValue
    let tooltipText = isDisabled ? nil : name
    toolTip = tooltipText
    nameLabel.toolTip = tooltipText
    iconImageView.toolTip = tooltipText
    loadingIndicator.stopAnimation(nil)
    loadingIndicator.isHidden = true
    updateHighlight()
  }

  public func configureLoading() {
    endRename()
    nameLines = ""
    symbol = nil
    nameLabel.stringValue = ""
    nameLabel.isHidden = true
    icon = nil
    darkenedIcon = nil
    iconImageView.image = nil
    iconImageView.isHidden = true
    toolTip = nil
    nameLabel.toolTip = nil
    iconImageView.toolTip = nil
    loadingIndicator.isHidden = false
    loadingIndicator.startAnimation(nil)
  }

  public func configureForRename(
    initialText: String,
    textSize: CGFloat,
    commit: @escaping (String) -> Void,
    cancel: @escaping () -> Void
  ) {
    nameLabel.isHidden = true
    labelBackdrop.isHidden = true

    let field: NSTextField
    if let existing = renameField {
      field = existing
    } else {
      field = NSTextField()
      field.isBezeled = true
      field.bezelStyle = .roundedBezel
      field.isEditable = true
      field.isSelectable = true
      field.usesSingleLineMode = true
      field.lineBreakMode = .byTruncatingMiddle
      field.font = .systemFont(ofSize: textSize)
      field.alignment = .center
      field.translatesAutoresizingMaskIntoConstraints = false
      addSubview(field)
      NSLayoutConstraint.activate([
        field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
        field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        field.topAnchor.constraint(equalTo: iconImageView.bottomAnchor, constant: FolderIconViewSettings.iconLabelSpacing),
      ])
      renameField = field
    }

    field.stringValue = initialText
    field.font = .systemFont(ofSize: textSize)
    field.isHidden = false

    let delegate = RenameDelegate(commit: commit, cancel: cancel)
    field.delegate = delegate
    renameDelegate = delegate
  }

  public func endRename() {
    renameField?.isHidden = true
    renameField?.delegate = nil
    renameDelegate = nil
    nameLabel.isHidden = false
    updateHighlight()
  }

  /// The icon and name, which a marquee must touch to select the item.
  public var contentFrames: [NSRect] { [iconImageView.frame, nameLabel.frame] }

  /// Finder's icon-view drag image: the icon without its backdrop, and the
  /// name in white on its accent capsule.
  public var draggingImageComponents: [NSDraggingImageComponent] {
    var components: [NSDraggingImageComponent] = []
    if let icon, !iconImageView.isHidden {
      let box = iconImageView.frame
      let frame = NSRect(x: box.midX - icon.size.width / 2, y: box.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height)
      components.append(DragImageComponents.icon(icon, frame: frame))
    }
    if !nameLabel.isHidden, let font = nameLabel.font {
      components.append(DragImageComponents.label(
        nameLines,
        font: font,
        textFrame: nameLabel.frame,
        textColor: .white,
        alignment: .center,
        lineBreakMode: .byWordWrapping,
        backdrop: .init(
          frame: labelBackdrop.frame,
          color: .selectedContentBackgroundColor,
          cornerRadius: labelBackdrop.cornerRadius
        ),
        appearance: effectiveAppearance
      ))
    }
    return components
  }

  /// Selected items take Finder's icon-view look in either style. The
  /// highlight keeps its style's look, and beside a selection the icon
  /// view's drops the accent name, so it reads as a position, not a pick.
  private func updateHighlight() {
    let showsSelection = mark == .selected || (mark == .highlighted && selectionStyle == .icon)
    let showsBackdrop = showsSelection || (mark == .focused && selectionStyle == .icon)
    let darkens = (mark == .highlighted || mark == .focused) && selectionStyle == .grid
    iconBackdrop.isHidden = !showsBackdrop
    labelBackdrop.isHidden = !showsSelection || nameLabel.isHidden
    labelBackdrop.fillColor = isEmphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
    if showsSelection {
      updateName(color: isEmphasized ? .white : .labelColor, symbolColor: isEmphasized ? .white : .secondaryLabelColor)
    } else {
      updateName(color: isDisabled ? .tertiaryLabelColor : .labelColor, symbolColor: isDisabled ? .tertiaryLabelColor : .secondaryLabelColor)
    }
    if darkens, darkenedIcon == nil, let icon {
      darkenedIcon = Self.darkened(icon)
    }
    iconImageView.image = darkens ? darkenedIcon : icon
  }

  /// The name in `color`, after the symbol in `symbolColor` and a space when there is one, centered on the first line's text.
  private func updateName(color: NSColor, symbolColor: NSColor) {
    nameLabel.textColor = color
    guard let symbol, let font = nameLabel.font else { return nameLabel.stringValue = nameLines }

    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    paragraph.lineBreakMode = .byWordWrapping
    let attachment = NSTextAttachment()
    attachment.image = symbol.withSymbolConfiguration(.init(paletteColors: [symbolColor]))
    attachment.bounds = NSRect(x: 0, y: (font.capHeight - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height)
    let text = NSMutableAttributedString(attachment: attachment)
    text.append(NSAttributedString(string: " " + nameLines))
    text.addAttributes([.font: font, .foregroundColor: color, .paragraphStyle: paragraph], range: NSRange(location: 0, length: text.length))
    nameLabel.attributedStringValue = text
  }

  /// The icon with a black wash over its opaque pixels only, as the Dock
  /// darkens a pressed item.
  private static func darkened(_ icon: NSImage) -> NSImage {
    NSImage(size: icon.size, flipped: false) { rect in
      icon.draw(in: rect)
      NSColor.black.withAlphaComponent(gridHighlightDarkening).set()
      rect.fill(using: .sourceAtop)
      return true
    }
  }

  /// A copy of the icon sized to fit a square of `side`, keeping its shape, so a wide thumbnail stays wide.
  private static func fitted(_ icon: NSImage?, in side: CGFloat) -> NSImage? {
    guard let icon, let copy = icon.copy() as? NSImage else { return icon }
    let longest = max(icon.size.width, icon.size.height)
    guard longest > 0 else { return copy }
    copy.size = NSSize(width: (icon.size.width * side / longest).rounded(), height: (icon.size.height * side / longest).rounded())
    return copy
  }

  private static func iconBackdropPadding(forIconSize iconSize: CGFloat) -> CGFloat {
    max(iconBackdropMinPadding, round(iconSize * iconBackdropPaddingRatio))
  }

  private static func iconBackdropCornerRadius(forIconSize iconSize: CGFloat) -> CGFloat {
    max(iconBackdropMinCornerRadius, round(iconSize * iconBackdropCornerRatio))
  }
}

/// A rounded rectangle in a dynamic color, redrawn when the appearance changes.
public final class RoundedFillView: NSView {
  public var fillColor: NSColor = .clear {
    didSet { needsDisplay = true }
  }

  public var cornerRadius: CGFloat = 0 {
    didSet { needsDisplay = true }
  }

  override public func draw(_: NSRect) {
    fillColor.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
  }

  override public func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

/// Label that draws like an NSMenu item title. Inside NSGlassEffectView an
/// NSTextField resolves its effective appearance to vibrantLight/vibrantDark,
/// where `labelColor` is lighter (~70% black) than the flat 85% black that
/// NSMenu and the Dock's folder list draw. Pinning the label to its host's
/// plain aqua/darkAqua appearance (and opting out of vibrancy) restores the
/// system value. A pinned appearance no longer follows its host, so the host
/// calls `syncAppearance()` when its own appearance changes.
public final class MenuLabel: NSTextField {
  override public var allowsVibrancy: Bool { false }

  override public func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    syncAppearance()
  }

  public func syncAppearance() {
    guard let host = superview else { return }
    let match = host.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
    if appearance?.name != match { appearance = NSAppearance(named: match) }
  }
}

/// Ends a rename field's editing: Escape cancels, anything else commits once.
public final class RenameDelegate: NSObject, NSTextFieldDelegate {
  private let commit: (String) -> Void
  private let cancel: () -> Void
  private var cancelled = false
  private var committed = false

  public init(commit: @escaping (String) -> Void, cancel: @escaping () -> Void) {
    self.commit = commit
    self.cancel = cancel
  }

  public func control(_ control: NSControl, textView _: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
      cancelled = true
      control.window?.makeFirstResponder(nil)
      return true
    }
    return false
  }

  public func controlTextDidEndEditing(_ obj: Notification) {
    guard !committed, let field = obj.object as? NSTextField else { return }
    committed = true
    if cancelled {
      cancel()
    } else {
      commit(field.stringValue)
    }
  }
}
