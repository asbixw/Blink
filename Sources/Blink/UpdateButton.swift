import AppKit
import BlinkCore

/// Looks for a new version once a day and installs it when the user says so.
final class Updates {
  private(set) var available: Release?, working = false
  var onChange: (() -> Void)?
  private var timer: Timer?, last = Date.distantPast
  var title: String { working ? "Updating…" : available.map { "Update to \($0.version)" } ?? "Check for Updates…" }

  func start() {
    look(); timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.look() }; timer?.tolerance = 300
  }
  private func look() {
    guard !working, Date().timeIntervalSince(last) > 86_000 else { return }
    // A failed check, such as one made offline, is tried again within the hour.
    Task { @MainActor in guard let r = try? await Updater.check() as Release?? else { return }; if !self.working { self.available = r }; self.last = Date(); self.onChange?() }
  }
  /// Installs the version already found, or looks for one and says so when there is none.
  func press() {
    guard !working else { return }; working = true; onChange?()
    Task { @MainActor in
      do {
        guard let r = try await Updater.check() else { finish(nil); say("Blink is up to date", "Version \(Updater.current) is the newest."); return }
        available = r; onChange?()
        try await Updater.install(r); Updater.reopenAfterQuit(); NSApp.terminate(nil)
      } catch { finish(available); say("Blink wasn’t updated", error.localizedDescription, offerPage: true) }
    }
  }
  private func finish(_ r: Release?) { working = false; available = r; onChange?() }
  private func say(_ title: String, _ text: String, offerPage: Bool = false) {
    let a = NSAlert(); a.messageText = title; a.informativeText = text; a.addButton(withTitle: "OK"); if offerPage { a.addButton(withTitle: "Open Download Page") }
    NSApp.activate(ignoringOtherApps: true); if a.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(Updater.page) }
  }
}
