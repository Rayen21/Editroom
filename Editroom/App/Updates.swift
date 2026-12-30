import Combine
import Foundation
#if canImport(Sparkle)
import Sparkle

/// Software updates through Sparkle, the same as Compositor's: the feed is appcast.xml on main (SUFeedURL in
/// Info.plist), each update is signed with the key whose public half is SUPublicEDKey, and an update found is
/// offered in UpdateDriver's alert with what's new listed under it. scripts/release.sh and publish.sh make them.
@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()

    /// False while a check is already running.
    @Published private(set) var canCheck = false
    private let driver = UpdateDriver()
    private let delegate = UpdaterDelegate()
    private var updater: SPUUpdater?

    /// Test and helper launches (`--open`, `--magic-local`, …) never check: an update alert would stop them.
    private var active: Bool { !CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") } }

    /// Started a moment after launch, so a first-run prompt never holds up the editor window.
    func start() {
        guard active, updater == nil else { return }
        let u = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: delegate)
        driver.updater = u
        do { try u.start() } catch { NSLog("Sparkle didn't start: \(error)"); return }
        updater = u
        u.publisher(for: \.canCheckForUpdates).receive(on: RunLoop.main).assign(to: &$canCheck)
        #if DEBUG
        // Trying an update against a local feed: check straight away.
        if UserDefaults.standard.string(forKey: "UpdateFeedURL") != nil { u.checkForUpdates() }
        #endif
    }

    func check() { updater?.checkForUpdates() }

    var automatic: Bool {
        get { updater?.automaticallyChecksForUpdates ?? false }
        set { objectWillChange.send(); updater?.automaticallyChecksForUpdates = newValue }
    }

    var lastCheck: Date? { updater?.lastUpdateCheckDate }
    var running: Bool { updater != nil }
}
#else
import AppKit

/// Built without Sparkle, by scripts/build-cn.sh with only the Command Line Tools: the appcast the original
/// checks is read here by hand. A newer version is reported — with its release page and what's new — but never
/// installed: the Chinese edition stays in place until it is rebuilt from source. SUFeedURL in Info.plist says
/// where to look; Settings' automatic toggle and Check for Updates button work as before.
@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()

    /// False while a check is already running.
    @Published private(set) var canCheck = false
    private var checking = false

    /// Test and helper launches (`--open`, `--magic-local`, …) never check: an update alert would stop them.
    private var active: Bool { !CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") } }

    private var feed: URL? { (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String).flatMap(URL.init(string:)) }

    /// Started a moment after launch, so a first-run prompt never holds up the editor window.
    func start() {
        guard active, feed != nil else { return }
        canCheck = true
        if automatic { Task { await check(quiet: true) } }
    }

    func check() { Task { await check(quiet: false) } }

    var automatic: Bool {
        get { UserDefaults.standard.object(forKey: "CNCheckAutomatically") as? Bool ?? true }
        set { objectWillChange.send(); UserDefaults.standard.set(newValue, forKey: "CNCheckAutomatically") }
    }

    var lastCheck: Date? { UserDefaults.standard.object(forKey: "CNLastCheck") as? Date }

    /// Settings greys its controls unless this is true: there is a feed, so checks can run.
    var running: Bool { feed != nil }

    private func check(quiet: Bool) async {
        guard !checking, let url = feed else { return }
        checking = true
        canCheck = false
        defer { checking = false; canCheck = true; UserDefaults.standard.set(Date(), forKey: "CNLastCheck") }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            guard let newer = Updates.newest(in: String(decoding: data, as: UTF8.self)),
                  Updates.compare(newer.version, current) > 0 else {
                if !quiet { Updates.alert("You're up to date!", "Version \(current) is the newest in the feed.") }
                return
            }
            Updates.alert("A new version is available",
                          "Version \(newer.version) (you have \(current)).\n\n\(newer.changes)\n\nThe Chinese edition is updated by rebuilding it from source.",
                          opening: newer.link)
        } catch {
            if !quiet { Updates.alert("Couldn't check for updates", error.localizedDescription) }
        }
    }

    struct Release { let version: String; let link: String; let changes: String }

    /// The newest item in a Sparkle appcast, with its release page and what's new.
    static func newest(in feed: String) -> Release? {
        var best: Release?
        for chunk in feed.components(separatedBy: "<item>").dropFirst() {
            guard let v = Updates.between(chunk, "<sparkle:shortVersionString>", "</sparkle:shortVersionString>"), !v.isEmpty else { continue }
            if best == nil || compare(v, best!.version) > 0 {
                best = Release(version: v, link: Updates.between(chunk, "<link>", "</link>") ?? "",
                               changes: Updates.between(chunk, "<changes><![CDATA[", "]]>") ?? "")
            }
        }
        return best
    }

    /// Version compare by number, one component at a time.
    static func compare(_ a: String, _ b: String) -> Int {
        let xs = a.split(separator: ".").map { Int($0) ?? 0 }, ys = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(xs.count, ys.count) {
            let d = (i < xs.count ? xs[i] : 0) - (i < ys.count ? ys[i] : 0)
            if d != 0 { return d }
        }
        return 0
    }

    private static func between(_ s: String, _ open: String, _ close: String = ">") -> String? {
        guard let a = s.range(of: open) else { return nil }
        let rest = s[a.upperBound...]
        guard let b = rest.range(of: close) else { return nil }
        return String(rest[..<b.lowerBound])
    }

    private static func alert(_ message: String, _ info: String, opening: String? = nil) {
        let a = NSAlert()
        a.messageText = message
        a.informativeText = info
        if let opening, !opening.isEmpty {
            a.addButton(withTitle: "Open the release page")
            a.addButton(withTitle: "Not now")
            if a.runModal() == .alertFirstButtonReturn, let u = URL(string: opening) { NSWorkspace.shared.open(u) }
        } else {
            a.addButton(withTitle: "OK")
            a.runModal()
        }
    }
}
#endif
