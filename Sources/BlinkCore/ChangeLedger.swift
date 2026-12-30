/// Remembers which folders changed on disk and still have to be read again. A pure value, so
/// `ChangeModel.swift` in the tests can run it through every order of events. `IndexService` holds
/// its lock around each call, and reads disk only on its serial `work` queue.
public struct ChangeLedger: Hashable, Sendable {
  private var changed = Set<String>()
  public private(set) var scanning = false
  /// macOS dropped some reports, so only a full rescan can tell what changed.
  public private(set) var lost = false
  public init() {}

  public mutating func report(_ folders: some Sequence<String>, lost dropped: Bool = false) { changed.formUnion(folders); if dropped { lost = true } }
  public mutating func beginScan() { scanning = true; lost = false }
  /// Folders reported during the scan stay on the list: the scan may have read them too early.
  public mutating func endScan() { scanning = false }
  /// The folders to read now. Nothing while a scan runs, because its result would replace the list being updated.
  public mutating func take() -> Set<String> { if scanning { return [] }; defer { changed = [] }; return changed }
  public var settled: Bool { !scanning && !lost && changed.isEmpty }
}
