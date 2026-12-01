import AppKit

/// Drags that carry no file URL but that Finder still turns into files: file
/// promises (Photos, Mail, browser images), web links, contact cards, images,
/// and text.
public enum DroppedContent {
  case promises([NSFilePromiseReceiver])
  case documents([Document])

  public nonisolated struct Document: Sendable {
    public let filename: String
    public let data: Data
  }

  private static let urlName = NSPasteboard.PasteboardType("public.url-name")
  private static let vCard = NSPasteboard.PasteboardType("public.vcard")
  private static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff]
  private static let textTypes: [NSPasteboard.PasteboardType] = [.string, .rtf, .html]

  public static var pasteboardTypes: [NSPasteboard.PasteboardType] {
    NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
      + [.URL, vCard] + imageTypes + textTypes
  }

  /// Checks types only, so it is cheap enough for every drag update.
  public static func operation(for info: NSDraggingInfo) -> NSDragOperation {
    let types = Set(info.draggingPasteboard.types ?? [])
    guard !types.isDisjoint(with: pasteboardTypes) else { return [] }
    let allowed = info.draggingSourceOperationMask
    return [NSDragOperation.copy, .generic, .link].first { allowed.contains($0) } ?? []
  }

  /// Read during the drop itself; the drag pasteboard is not valid afterwards.
  public static func read(from pasteboard: NSPasteboard) -> DroppedContent? {
    if let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
       !receivers.isEmpty {
      return .promises(receivers)
    }
    let documents = (pasteboard.pasteboardItems ?? []).compactMap { document(from: $0) }
    return documents.isEmpty ? nil : .documents(documents)
  }

  private static func document(from item: NSPasteboardItem) -> Document? {
    if let string = item.string(forType: .URL), let url = URL(string: string),
       let scheme = url.scheme?.lowercased(), scheme != "file",
       let data = try? PropertyListSerialization.data(
         fromPropertyList: ["URL": url.absoluteString], format: .binary, options: 0) {
      let fallback = String(localized: "Link", bundle: .module, comment: "The name of a file made from a dropped web link that has no title")
      let title = item.string(forType: urlName) ?? url.host() ?? fallback
      return Document(filename: filename(title, fallback: fallback, extension: "webloc"), data: data)
    }
    if let data = item.data(forType: vCard) {
      let name = String(data: data, encoding: .utf8)?
        .split(whereSeparator: \.isNewline)
        .first { $0.hasPrefix("FN:") }
        .map { String($0.dropFirst(3)) }
      return Document(filename: filename(name ?? "", fallback: String(localized: "Contact", bundle: .module, comment: "The name of a file made from a dropped contact that has no name"), extension: "vcf"), data: data)
    }
    // Finder clippings keep every flavor the source offered under "UTI-Data".
    var flavors: [String: Any] = [:]
    for type in imageTypes + [.rtf, .html] {
      if let data = item.data(forType: type) { flavors[type.rawValue] = data }
    }
    let text = item.string(forType: .string)
    if let text { flavors[NSPasteboard.PasteboardType.string.rawValue] = text }
    let isPicture = imageTypes.contains { flavors[$0.rawValue] != nil }
    guard isPicture || text?.isEmpty == false,
          let data = try? PropertyListSerialization.data(
            fromPropertyList: ["UTI-Data": flavors], format: .binary, options: 0) else { return nil }
    return isPicture
      ? Document(filename: String(localized: "Picture Clipping", bundle: .module) + ".pictClipping", data: data)
      : Document(filename: filename(text ?? "", fallback: String(localized: "Text Clipping", bundle: .module), extension: "textClipping"), data: data)
  }

  /// Names follow Finder: the first line of the title, without path separators.
  private static func filename(_ title: String, fallback: String, extension pathExtension: String) -> String {
    let line = title.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    var base = line.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
      .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
    if base.count > 60 { base = String(base.prefix(60)).trimmingCharacters(in: .whitespaces) + "…" }
    return "\(base.isEmpty ? fallback : base).\(pathExtension)"
  }

  /// Calls `onItem` once per written file with its name and any error.
  public func write(to destination: URL, retaining access: SecurityScopedURLAccess?,
             onItem: @escaping @MainActor (String, Error?) -> Void) {
    switch self {
    case let .documents(documents):
      for document in documents {
        FileOperations.run(retaining: access, {
          let target = UniqueDestination.url(forFilename: document.filename, in: destination)
          try document.data.write(to: target, options: .withoutOverwriting)
        }) { result in
          if case let .failure(error) = result { onItem(document.filename, error) } else { onItem(document.filename, nil) }
        }
      }
    case let .promises(receivers):
      // Sources choose their own names, so receive privately and then take a unique name.
      let staging = FileManager.default.temporaryDirectory
        .appending(path: "FolderKit-\(UUID().uuidString)", directoryHint: .isDirectory)
      do {
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
      } catch {
        onItem(String(localized: "dropped item", bundle: .module, comment: "Stands in for the name of an item that could not be received"), error)
        return
      }
      let queue = OperationQueue()
      queue.qualityOfService = .userInitiated
      for receiver in receivers {
        receiver.receivePromisedFiles(atDestination: staging, options: [:], operationQueue: queue) { received, error in
          let name = received.lastPathComponent
          DispatchQueue.main.async {
            if let error { onItem(name, error); return }
            FileOperations.run(retaining: access, {
              let target = UniqueDestination.url(forFilename: name, in: destination)
              try FileOperations.transfer(received, to: target, move: true)
              let fm = FileManager.default
              if (try? fm.contentsOfDirectory(atPath: staging.path(percentEncoded: false)))?.isEmpty == true {
                try? fm.removeItem(at: staging)
              }
            }) { result in
              if case let .failure(error) = result { onItem(name, error) } else { onItem(name, nil) }
            }
          }
        }
      }
    }
  }
}
