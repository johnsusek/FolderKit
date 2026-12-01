import CoreServices
import Foundation
import Synchronization

/// Tells a listing when the entries of the folder it shows may have changed,
/// from any process, through an FSEvents stream on that folder.
///
/// Iterating `changes(in:)` yields once as soon as the stream is live, so the
/// first listing can't miss a change made while it was being set up, then
/// once per delivered batch. The stream buffers a single pending change, so a
/// consumer that lists after each one never overlaps itself and a burst
/// collapses into one more listing. Ending the iteration releases the stream.
public nonisolated enum FolderWatcher {
  /// FSEvents groups events over this long; the first one after a quiet spell
  /// is delivered at once.
  static let latency: CFTimeInterval = 0.5
  /// Network shares don't report other computers' changes, so a listing of one
  /// also re-lists this often while it's on screen.
  static let networkPollInterval: TimeInterval = 15
  /// Streams created and not yet released, across every listing.
  public static let openStreams = Mutex(0)

  public static func changes(in directory: URL) -> AsyncStream<Void> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let watch = FolderWatch(directory: directory, continuation: continuation)
      continuation.onTermination = { _ in watch.queue.async { watch.stop() } }
      watch.queue.async { watch.start() }
    }
  }
}

/// One stream and its state, confined to its own queue so a stalled network
/// mount only holds up its own listing.
nonisolated private final class FolderWatch: @unchecked Sendable {
  let queue = DispatchQueue(label: "net.johnsolo.FolderKit.watch", qos: .utility)
  private let directory: URL
  private let continuation: AsyncStream<Void>.Continuation
  private var watchedPath = ""
  private var stream: FSEventStreamRef?
  private var poll: DispatchSourceTimer?
  private var isStopped = false

  init(directory: URL, continuation: AsyncStream<Void>.Continuation) {
    self.directory = directory
    self.continuation = continuation
  }

  func start() {
    guard !isStopped else { return }
    // A folder that can't be resolved or watched is still listed once, to show why.
    defer { continuation.yield() }
    guard let resolved = realpath(directory.path(percentEncoded: false), nil) else { return }
    let path = String(cString: resolved)
    free(resolved)
    watchedPath = Self.comparable(path)

    var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
    let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
      guard let info else { return }
      Unmanaged<FolderWatch>.fromOpaque(info).takeUnretainedValue().received(count: count, paths: paths, flags: flags)
    }
    guard let stream = FSEventStreamCreate(nil, callback, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), FolderWatcher.latency, flags) else { return }
    FSEventStreamSetDispatchQueue(stream, queue)

    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      return
    }

    self.stream = stream
    FolderWatcher.openStreams.withLock { $0 += 1 }
    guard (try? directory.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false else { return }
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + FolderWatcher.networkPollInterval, repeating: FolderWatcher.networkPollInterval, leeway: .seconds(2))
    timer.setEventHandler { [continuation] in continuation.yield() }
    timer.resume()
    poll = timer
  }

  func stop() {
    isStopped = true
    poll?.cancel()
    poll = nil
    guard let stream else { return }
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
    self.stream = nil
    FolderWatcher.openStreams.withLock { $0 -= 1 }
  }

  /// Directory-level events name the folder whose entries changed. Only the
  /// watched folder's own entries matter, unless FSEvents asks for a rescan
  /// of it or of a folder above it.
  private func received(count: Int, paths: UnsafeMutableRawPointer, flags: UnsafePointer<FSEventStreamEventFlags>) {
    guard !isStopped, let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
    let rescan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)

    for (index, path) in paths.prefix(count).enumerated() {
      let eventPath = Self.comparable(path)
      let isAbove = flags[index] & rescan != 0 && (eventPath == "/" || watchedPath.hasPrefix(eventPath + "/"))
      guard eventPath == watchedPath || isAbove else { continue }
      continuation.yield()
      return
    }
  }

  /// Without trailing slashes, case or normalization differences: a false
  /// match costs one listing, a missed one a stale listing.
  private static func comparable(_ path: String) -> String {
    var trimmed = path
    while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
    return trimmed.precomposedStringWithCanonicalMapping.lowercased()
  }
}
