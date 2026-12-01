import AppKit
@testable import FolderKit
import Darwin
import Testing

extension FolderKitTests {
  @Suite final class LinkTests {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: "/tmp/FolderKitLinks-" + UUID().uuidString)
    let folder: URL
    let file: URL
    let child: URL
    let folderLink: URL
    let fileLink: URL
    let chain: URL
    let broken: URL
    let loop: URL
    let cycleA: URL
    let packageLink: URL
    let alias: URL

    init() throws {
      folder = root.appendingPathComponent("folder")
      file = root.appendingPathComponent("file.txt")
      child = folder.appendingPathComponent("child")
      alias = root.appendingPathComponent("Folder alias")
      try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
      try Data("payload".utf8).write(to: file)
      try FileManager.default.createDirectory(at: root.appendingPathComponent("Example.app"), withIntermediateDirectories: true)
      folderLink = try Self.link("folder-link", to: "folder", in: root)
      fileLink = try Self.link("file-link", to: "file.txt", in: root)
      chain = try Self.link("chain", to: "folder-link", in: root)
      broken = try Self.link("broken.txt", to: "missing", in: root)
      _ = try Self.link("broken 2.txt", to: "missing", in: root)
      loop = try Self.link("loop", to: "loop", in: root)
      cycleA = try Self.link("cycle-a", to: "cycle-b", in: root)
      _ = try Self.link("cycle-b", to: "cycle-a", in: root)
      packageLink = try Self.link("package-link", to: "Example.app", in: root)
      try URL.writeBookmarkData(try folder.bookmarkData(options: [.suitableForBookmarkFile]), to: alias)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    static func link(_ name: String, to target: String, in root: URL) throws -> URL {
      let url = root.appendingPathComponent(name)
      try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
      return url
    }

    @Test func linksAliasesAndBrokenLinksListWithIcons() async throws {
      let folderEntry = try #require(DirectoryEntry.make(from: folderLink))
      #expect(folderEntry.isSymbolicLink && folderEntry.isLink && folderEntry.isCascadable)
      #expect(folderEntry.url == folderLink)
      #expect(folderEntry.browsingURL.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path)
      #expect(!folderEntry.canLoadThumbnail)
      #expect(DirectoryEntry.make(from: chain)?.isCascadable == true)
      let aliasEntry = try #require(DirectoryEntry.make(from: alias))
      #expect(aliasEntry.isAliasFile && aliasEntry.isCascadable && aliasEntry.url == alias)
      #expect(aliasEntry.browsingURL.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path)
      let fileEntry = try #require(DirectoryEntry.make(from: fileLink))
      #expect(fileEntry.isLink && !fileEntry.isCascadable && !fileEntry.canLoadThumbnail)
      let packageEntry = try #require(DirectoryEntry.make(from: packageLink))
      #expect(packageEntry.isPackage && !packageEntry.isCascadable)

      for url in [broken, loop, cycleA] {
        let entry = try #require(DirectoryEntry.make(from: url))
        #expect(entry.isLink && entry.linkTargetURL == nil && !entry.isCascadable)
      }

      let listed = DirectoryEntry.enumerate(directory: root, order: ListingOrder())

      for url in [folderLink, fileLink, alias, broken, loop, cycleA] {
        #expect(listed.contains { $0.url.lastPathComponent == url.lastPathComponent })
      }

      _ = NSApplication.shared
      #expect(!FileThumbnailProvider.imagePolicy(for: fileEntry, showsThumbnails: nil).loadsThumbnail)
      await FileThumbnailProvider.load(for: folderEntry, size: 16, scale: 2)
      #expect(FileThumbnailProvider.icon(for: folderEntry, size: 16).size.width > 0)
    }

    // Force one optional field to fail while the rest of the real metadata works.
    @Test func metadataFailuresKeepEntries() throws {
      let entry = try #require(DirectoryEntry.make(from: folder, readValues: { url, keys in
        if keys.contains(.localizedTypeDescriptionKey) { throw CocoaError(.fileReadUnknown) }

        return try url.resourceValues(forKeys: keys)
      }))
      #expect(entry.isDirectory && entry.isCascadable && entry.kind == nil && entry.name == "folder")
      let noMetadata = try #require(DirectoryEntry.make(from: file, readValues: { _, _ in throw CocoaError(.fileReadNoPermission) }))
      #expect(noMetadata.url == file && noMetadata.name == "file.txt")
    }

    @Test func nameCollisionsAndMovesThroughLinks() {
      let candidate = UniqueDestination.url(forFilename: "broken.txt", in: root)
      #expect(candidate.lastPathComponent == "broken 3.txt")
      #expect(!FileMoveSafety.canPlace(folder, in: folderLink))
      #expect(!FileMoveSafety.canPlace(folder, in: chain.appendingPathComponent("child")))
      #expect(FileMoveSafety.canPlace(folderLink, in: folder))
      // The source's parent can itself be a link.
      #expect(!FileMoveSafety.canPlace(folderLink.appendingPathComponent("child"), in: child))
    }

    @Test func copyAndRenameKeepTheLink() async throws {
      let fileLink = fileLink
      let copied = root.appendingPathComponent("copied-link")
      let renamed = root.appendingPathComponent("renamed-link")
      try await onFileQueue {
        try FileOperations.transfer(fileLink, to: copied, move: false)
        try FileOperations.transfer(copied, to: renamed, move: true)
      }
      let renamedTarget = try fm.destinationOfSymbolicLink(atPath: renamed.path)
      #expect(renamedTarget == "file.txt")
      try fm.removeItem(at: renamed)
      let targetData = try Data(contentsOf: file)
      #expect(targetData == Data("payload".utf8))
    }

    // Exercise the same Trash call as the menu, always passing the entry's own
    // URL. The links sit on a scratch volume, so they go to its Trash.
    @Test func trashRemovesLinksAndKeepsTargets() async throws {
      let volume = try TemporaryVolume(in: root)
      defer { volume.detach() }
      let trashLinks = try [Self.link("trash-file", to: file.path, in: volume.url), Self.link("trash-folder", to: folder.path, in: volume.url), Self.link("trash-broken", to: "missing", in: volume.url), Self.link("trash-loop", to: "trash-loop", in: volume.url)]
      let trashedURLs = try await onFileQueue {
        try trashLinks.compactMap { url in
          var result: NSURL?
          try FileManager.default.trashItem(at: url, resultingItemURL: &result)
          return result as URL?
        }
      }

      for url in trashLinks {
        #expect((try? fm.attributesOfItem(atPath: url.path)) == nil)
      }

      let remainingPayload = try Data(contentsOf: file)
      #expect(remainingPayload == Data("payload".utf8))
      #expect(fm.fileExists(atPath: child.path))
      #expect(trashedURLs.count == trashLinks.count)

      for url in trashedURLs {
        let type = try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        #expect(type == .typeSymbolicLink)
      }
    }

    @Test func specialFilesUseIconsAndRegularFilesKeepThumbnails() async throws {
      let fifo = root.appendingPathComponent("pipe.png")
      #expect(mkfifo(fifo.path, 0o600) == 0)
      let socketURL = root.appendingPathComponent("socket.png")
      let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
      try #require(socketFD >= 0)
      defer { Darwin.close(socketFD) }
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
      let pathBytes = Array(socketURL.path.utf8) + [0]
      try withUnsafeMutableBytes(of: &address.sun_path) { bytes in
        try #require(pathBytes.count <= bytes.count)
        bytes.copyBytes(from: pathBytes)
      }
      let bindStatus = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
      }
      #expect(bindStatus == 0)
      var specialFiles = [fifo, socketURL, URL(fileURLWithPath: "/dev/null")]
      let disk = URL(fileURLWithPath: "/dev/disk0")

      if (try? fm.attributesOfItem(atPath: disk.path)[.type]) as? FileAttributeType == .typeBlockSpecial {
        specialFiles.append(disk)
      }

      for url in specialFiles {
        let special = try #require(DirectoryEntry.make(from: url))
        #expect(!special.isRegularFile && !special.canLoadThumbnail)

        for setting: Bool? in [nil, false, true] {
          let policy = FileThumbnailProvider.imagePolicy(for: special, showsThumbnails: setting)
          #expect(!policy.loadsThumbnail && policy.usesFileTypeIcon)
        }

        // A misleading image extension must not cause a read of a pipe or socket.
        await FileThumbnailProvider.load(for: special, size: 16, scale: 2, showsThumbnails: true)
      }

      let regular = try #require(DirectoryEntry.make(from: file))
      #expect(regular.isRegularFile && regular.canLoadThumbnail)
      let noMetadata = try #require(DirectoryEntry.make(from: file, readValues: { _, _ in throw CocoaError(.fileReadNoPermission) }))
      #expect(!noMetadata.canLoadThumbnail)
      let unknownType = try #require(DirectoryEntry.make(from: file, readValues: { url, keys in
        if keys.contains(.isRegularFileKey) { throw CocoaError(.fileReadNoPermission) }

        return try url.resourceValues(forKeys: keys)
      }))
      #expect(!unknownType.canLoadThumbnail)
    }
  }
}
