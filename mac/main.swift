import Cocoa
import WebKit
import ServiceManagement
import WidgetKit

// Limit Meter – desktop widget with real usage limits.
// Sources (local files only, no credentials):
//   Claude Code: ~/.claude/limit-meter.json   (written by statusline.sh, bundled in the app)
//   Codex:       ~/.codex/sessions/**/*.jsonl (rate_limits in token_count events)
//   Antigravity: its local language server (127.0.0.1, port + token from ~/.gemini/antigravity/daemon/hub_*.json),
//                GetUserStatus → quotaInfo of the Gemini models

let kFrame = "limit-meter-origin-v2"

// sizes match the native macOS widgets on this display: small square, medium, large
let sizes: [(id: String, title: String, width: CGFloat, height: CGFloat)] = [
    ("small", "Small", 163, 163), ("medium", "Medium", 344, 162), ("large", "Large", 344, 343),
]
let barIds: [(id: String, title: String)] = [
    ("claude-5h", "Claude · 5 h"), ("claude-7d", "Claude · week"),
    ("codex-5h", "Codex · 5 h"), ("codex-7d", "Codex · week"),
    ("agy-gemini", "Antigravity · Gemini"),
]
var sizeId: String {
    get {
        let v = UserDefaults.standard.string(forKey: "limit-meter-size") ?? "medium"
        return v == "compact" ? "small" : v
    }
    set { UserDefaults.standard.set(newValue, forKey: "limit-meter-size") }
}
var hiddenBars: [String] {
    get { UserDefaults.standard.stringArray(forKey: "limit-meter-hidden") ?? [] }
    set { UserDefaults.standard.set(newValue, forKey: "limit-meter-hidden") }
}
var size: NSSize {
    let sz = sizes.first { $0.id == sizeId } ?? sizes[1]
    return NSSize(width: sz.width, height: sz.height)
}
let home = FileManager.default.homeDirectoryForCurrentUser

// MARK: data

func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }

func epoch(_ v: Any?) -> Double? {
    if let n = num(v) { return n > 1e12 ? n / 1000 : n }
    if let s = v as? String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d.timeIntervalSince1970 }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)?.timeIntervalSince1970
    }
    return nil
}

/// One bar: percent used, reset time and when the data was written (ms).
func bar(_ id: String, pct: Double?, reset: Double?, updated: Double?) -> [String: Any] {
    var b: [String: Any] = ["id": id]
    if let p = pct { b["pct"] = p }
    if let r = reset { b["resetAt"] = r * 1000 }
    if pct != nil, let u = updated { b["updated"] = u * 1000 }
    return b
}

/// A window whose reset time has passed is back to 0 %, but only while the measurement is recent.
/// Older than a day we simply do not know, so the bar shows "—" instead of a made-up 0 %.
func normalized(_ bars: [[String: Any]]) -> [[String: Any]] {
    let now = Date().timeIntervalSince1970 * 1000
    return bars.map { b in
        var b = b
        let reset = num(b["resetAt"])
        if reset == nil || reset! < now {
            b["resetAt"] = nil
            if now - (num(b["updated"]) ?? 0) > 86_400_000 { b["pct"] = nil } else if reset != nil { b["pct"] = 0 }
        }
        return b
    }
}

func newest(_ bars: [[String: Any]]) -> Double { bars.compactMap { num($0["updated"]) }.max() ?? 0 }

func antigravityBars() -> [[String: Any]] {
    let empty: [[String: Any]] = [["id": "agy-gemini"]]
    let dir = home.appendingPathComponent(".gemini/antigravity/daemon")
    guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return empty }
    for f in files where f.lastPathComponent.hasPrefix("hub_") && f.pathExtension == "json" {
        guard let d = try? Data(contentsOf: f), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let port = num(j["httpPort"]), let token = j["csrfToken"] as? String,
              let url = URL(string: "http://127.0.0.1:\(Int(port))/exa.language_server_pb.LanguageServerService/GetUserStatus") else { continue }
        var req = URLRequest(url: url, timeoutInterval: 4)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        req.setValue(token, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        req.httpBody = Data(#"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}}"#.utf8)
        var body: Data?
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, _, _ in body = data; sem.signal() }.resume()
        _ = sem.wait(timeout: .now() + 5)
        guard let b = body, let r = try? JSONSerialization.jsonObject(with: b) as? [String: Any],
              let us = r["userStatus"] as? [String: Any],
              let cfg = (us["cascadeModelConfigData"] as? [String: Any])?["clientModelConfigs"] as? [[String: Any]] else { continue }
        // the most used Gemini model decides (lowest remaining fraction)
        let quotas = cfg.filter { ($0["label"] as? String ?? "").lowercased().contains("gemini") }
            .compactMap { $0["quotaInfo"] as? [String: Any] }.filter { num($0["remainingFraction"]) != nil }
        guard let q = quotas.min(by: { num($0["remainingFraction"])! < num($1["remainingFraction"])! }) else { continue }
        let used = (1 - num(q["remainingFraction"])!) * 100
        return [bar("agy-gemini", pct: used, reset: epoch(q["resetTime"]), updated: Date().timeIntervalSince1970)]
    }
    return empty
}

// MARK: sharing between Macs (Dropbox)
// The installer records where the shared build lives (…/Limit-widget/dist);
// limits are shared next to it in …/Limit-widget/shared, newest wins.

/// Folder with the shared build (…/Limit-widget/dist). Found even when the installer never ran on this Mac.
func sourcePath() -> String? {
    if ReleaseCheck.repo != nil { return nil }   // a copy from GitHub Releases updates through GitHub, not Dropbox
    let fm = FileManager.default, d = UserDefaults.standard
    func ok(_ p: String) -> Bool { fm.fileExists(atPath: p + "/Limit Meter.app") }
    if let s = d.string(forKey: "limit-meter-source"), ok(s) { return s }
    var candidates = [Bundle.main.bundleURL.deletingLastPathComponent().path]   // started straight from dist
    let cloud = home.appendingPathComponent("Library/CloudStorage")
    for name in (try? fm.contentsOfDirectory(atPath: cloud.path)) ?? [] where name.hasPrefix("Dropbox") {
        candidates.append(cloud.path + "/" + name + "/___CODING-PROJECTS/Limit-widget/dist")
    }
    candidates.append(home.path + "/Dropbox/___CODING-PROJECTS/Limit-widget/dist")
    guard let found = candidates.first(where: { ok($0) }) else { return nil }
    d.set(found, forKey: "limit-meter-source")
    return found
}

var sharedDir: URL? {
    guard let src = sourcePath() else { return nil }
    return URL(fileURLWithPath: src).deletingLastPathComponent().appendingPathComponent("shared")
}

func readShared(_ name: String) -> [[String: Any]] {
    guard let u = sharedDir?.appendingPathComponent(name + ".json"), let d = try? Data(contentsOf: u),
          let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [] }
    // a reset before the measurement is impossible: old builds stamped stale Codex data as fresh
    return a.filter { (num($0["resetAt"]) ?? .infinity) > (num($0["updated"]) ?? 0) }
}

/// Use whichever is newer – this Mac's data or the shared copy – and publish ours when it is newer.
func merged(_ name: String, local: [[String: Any]]) -> [[String: Any]] {
    let shared = readShared(name)
    let l = newest(local), s = newest(shared)
    if l > s, let dir = sharedDir {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: local) {
            try? d.write(to: dir.appendingPathComponent(name + ".json"), options: .atomic)
        }
        return local
    }
    return s > 0 ? shared : local
}

// Claude every 30 minutes via Claude Code itself: `claude -p /usage` prints the plan limits
// (a local command, no model call). Claude Code keeps its own login fresh, nothing is read from the Keychain.
let claudeAPIInterval: TimeInterval = 30 * 60
var apiClaude: [[String: Any]] = []
var lastClaudeAPI = Date.distantPast

/// Last result of the /usage run – for troubleshooting.
func claudeStatus(_ msg: String) {
    let f = home.appendingPathComponent("Library/Application Support/LimitMeter/claude-status.txt")
    try? (ISO8601DateFormatter().string(from: Date()) + "  " + msg + "\n").write(to: f, atomically: true, encoding: .utf8)
}

/// "Dec 14 at 4:30pm (Europe/Prague)" → epoch seconds
/// "resets Dec 28 at 9:50pm (Europe/Prague)", "resets Jan 1, 2027 at 9am (Europe/Prague)"
func parseReset(_ text: String) -> Double? {
    let re = try! NSRegularExpression(pattern: #"resets ([A-Z][a-z]{2} \d{1,2})(?:, (\d{4}))?(?: at (\d{1,2}(?::\d{2})?[ap]m))?(?: \(([^)]+)\))?"#)
    guard let g = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    func grp(_ i: Int) -> String? { Range(g.range(at: i), in: text).map { String(text[$0]) } }
    let tz = grp(4).flatMap(TimeZone.init(identifier:)) ?? .current
    var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
    let year = grp(2) ?? String(cal.component(.year, from: Date()))
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz
    let time = grp(3) ?? "12:00am"
    f.dateFormat = time.contains(":") ? "MMM d yyyy h:mma" : "MMM d yyyy ha"
    guard var d = f.date(from: "\(grp(1)!) \(year) \(time.uppercased())") else { return nil }
    if grp(2) == nil, d.timeIntervalSinceNow < -86400 * 2 { d = cal.date(byAdding: .year, value: 1, to: d) ?? d }   // over New Year
    return d.timeIntervalSince1970
}

func fetchClaudeUsage() -> [[String: Any]]? {
    let dir = home.appendingPathComponent("Library/Application Support/LimitMeter")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    // Started by macOS we do not get the PATH from .zshrc, so add the usual install locations.
    p.arguments = ["-lc", #"PATH="$PATH:$HOME/.local/bin:$HOME/.claude/local:/opt/homebrew/bin:/usr/local/bin"; claude -p /usage"#]
    p.currentDirectoryURL = dir
    p.standardOutput = out; p.standardError = Pipe(); p.standardInput = FileHandle.nullDevice
    guard (try? p.run()) != nil else { claudeStatus("cannot start zsh"); return nil }
    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: killer)
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit(); killer.cancel()
    func line(_ prefix: String) -> String? { text.split(separator: "\n").map(String.init).first { $0.hasPrefix(prefix) } }
    func pct(_ l: String?) -> Double? {
        guard let l, let r = l.range(of: #"(\d+(?:\.\d+)?)% used"#, options: .regularExpression) else { return nil }
        return Double(l[r].replacingOccurrences(of: "% used", with: ""))
    }
    let session = line("Current session"), week = line("Current week (all models)")
    guard pct(session) != nil || pct(week) != nil else {
        claudeStatus("no limits in /usage output (exit \(p.terminationStatus)): " + String(text.prefix(200)))
        return nil
    }
    claudeStatus("ok")
    let now = Date().timeIntervalSince1970
    return [
        bar("claude-5h", pct: pct(session), reset: session.flatMap(parseReset), updated: now),
        bar("claude-7d", pct: pct(week), reset: week.flatMap(parseReset), updated: now),
    ]
}

/// Newest of: `claude -p /usage` (every 30 min) and the Claude Code statusline file.
func claudeLocal() -> [[String: Any]] {
    if Date().timeIntervalSince(lastClaudeAPI) >= claudeAPIInterval {
        lastClaudeAPI = Date()
        if let b = fetchClaudeUsage() { apiClaude = b }
        else { lastClaudeAPI = Date().addingTimeInterval(300 - claudeAPIInterval) }   // failed: retry in 5 minutes
    }
    let file = claudeBars()
    return newest(apiClaude) > newest(file) ? apiClaude : file
}

func claudeBars() -> [[String: Any]] {
    let url = home.appendingPathComponent(".claude/limit-meter.json")
    guard let data = try? Data(contentsOf: url),
          let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rl = j["rate_limits"] as? [String: Any] else {
        return [["id": "claude-5h"], ["id": "claude-7d"]]
    }
    let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    let upd = num(j["updated"]) ?? mod?.timeIntervalSince1970
    func w(_ k: String) -> [String: Any] { rl[k] as? [String: Any] ?? [:] }
    let f = w("five_hour"), s = w("seven_day")
    return [
        bar("claude-5h", pct: num(f["used_percentage"] ?? f["utilization"]), reset: epoch(f["resets_at"]), updated: upd),
        bar("claude-7d", pct: num(s["used_percentage"] ?? s["utilization"]), reset: epoch(s["resets_at"]), updated: upd),
    ]
}

func findKey(_ k: String, in obj: Any) -> [String: Any]? {
    if let d = obj as? [String: Any] {
        if let v = d[k] as? [String: Any] { return v }
        for v in d.values { if let r = findKey(k, in: v) { return r } }
    }
    return nil
}

struct CodexReading { let time: Double; let bars: [[String: Any]] }
var codexCache: [String: (mod: Date, reading: CodexReading?)] = [:]

/// The last real limits recorded in one Codex session file, with the time Codex recorded them.
func codexReading(_ u: URL) -> CodexReading? {
    guard let h = try? FileHandle(forReadingFrom: u) else { return nil }
    defer { try? h.close() }
    let end = h.seekToEndOfFile()
    h.seek(toFileOffset: end > 2_000_000 ? end - 2_000_000 : 0)
    let text = String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
    for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let time = epoch(obj["timestamp"]), let rl = findKey("rate_limits", in: obj) else { continue }
        let p = rl["primary"] as? [String: Any] ?? [:], s = rl["secondary"] as? [String: Any] ?? [:]
        guard num(p["used_percent"]) != nil || num(s["used_percent"]) != nil else { continue }   // e.g. "premium" has no windows
        return CodexReading(time: time, bars: [
            bar("codex-5h", pct: num(p["used_percent"]), reset: epoch(p["resets_at"]), updated: time),
            bar("codex-7d", pct: num(s["used_percent"]), reset: epoch(s["resets_at"]), updated: time),
        ])
    }
    return nil
}

/// Newest reading by recorded time. The file date is not enough: Codex also touches old sessions.
func codexBars() -> [[String: Any]] {
    let base = home.appendingPathComponent(".codex/sessions")
    let weekAgo = Date().addingTimeInterval(-8 * 86400)
    var files: [(URL, Date)] = []
    if let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.contentModificationDateKey]) {
        for case let u as URL in en where u.pathExtension == "jsonl" {
            if let d = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d > weekAgo { files.append((u, d)) }
        }
    }
    var best: CodexReading?
    for (u, mod) in files.sorted(by: { $0.1 > $1.1 }) {
        if let b = best, mod.timeIntervalSince1970 < b.time { break }   // the rest cannot be newer
        if codexCache[u.path]?.mod != mod { codexCache[u.path] = (mod, codexReading(u)) }
        if let r = codexCache[u.path]?.reading, r.time > (best?.time ?? 0) { best = r }
    }
    return best?.bars ?? [["id": "codex-5h"], ["id": "codex-7d"]]
}

// MARK: Claude Code connection

let settingsURL = home.appendingPathComponent(".claude/settings.json")
var statuslineCommand: String {
    "\"" + (Bundle.main.path(forResource: "statusline", ofType: "sh") ?? "") + "\""
}
func readSettings() -> [String: Any] {
    guard let d = try? Data(contentsOf: settingsURL),
          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
    return j
}
func claudeConnected() -> Bool {
    ((readSettings()["statusLine"] as? [String: Any])?["command"] as? String) == statuslineCommand
}

// MARK: self-update (the installer remembers where the shared build lives, e.g. in Dropbox)

func buildNumber(_ b: Bundle?) -> Int { Int(b?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0 }

// MARK: native widget (Edit Widgets gallery)
// The widget is sandboxed; it may only read ~/Library/Application Support/LimitMeter/.

let shortNames = ["claude-5h": "5 h", "claude-7d": "week", "codex-5h": "5 h", "codex-7d": "week", "agy-gemini": "Gemini"]
var lastWidgetJSON = Data()

func writeWidgetData(_ bars: [[String: Any]]) {
    let visible = barIds.filter { !hiddenBars.contains($0.id) }.map { b -> [String: Any] in
        var o = bars.first { $0["id"] as? String == b.id } ?? ["id": b.id]
        o["name"] = b.title; o["short"] = shortNames[b.id] ?? b.title
        o["updated"] = nil
        return o
    }
    guard let d = try? JSONSerialization.data(withJSONObject: visible, options: [.sortedKeys]), d != lastWidgetJSON else { return }
    lastWidgetJSON = d
    let dir = home.appendingPathComponent("Library/Application Support/LimitMeter")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? d.write(to: dir.appendingPathComponent("bars.json"), options: .atomic)
    WidgetCenter.shared.reloadAllTimelines()
}

// MARK: window

final class DragWebView: WKWebView {
    // ⌥ + drag moves the widget
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { (NSApp.delegate as? App)?.showContextMenu(event) }
        else if event.modifierFlags.contains(.option) { window?.performDrag(with: event) }
        else { super.mouseDown(with: event) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // right-click (or ctrl-click) opens the widget menu instead of the web menu
    override func rightMouseDown(with event: NSEvent) { (NSApp.delegate as? App)?.showContextMenu(event) }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate {
    var window: NSWindow!
    var web: DragWebView!
    var status: NSStatusItem!
    var timer: Timer?
    let refreshQueue = DispatchQueue(label: "limit-meter.refresh")   // serial: one refresh at a time
    var stream: FSEventStreamRef?
    var pending = false

    func defaultOrigin() -> NSPoint {
        // left column, under the native widgets (weather + calendar)
        let f = NSScreen.main!.frame
        return NSPoint(x: f.minX + 15, y: f.maxY - 416 - size.height)
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        if let src = sourcePath(), Bundle.main.bundleURL.deletingLastPathComponent().path == src,
           FileManager.default.fileExists(atPath: src + "/Install.command") {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = [src + "/Install.command"]
            try? p.run()
            NSApp.terminate(nil)
            return
        }
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.addUserScript(WKUserScript(source: "window.__NATIVE__ = true; window.__LANG__ = 'en';", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = DragWebView(frame: NSRect(origin: .zero, size: size), configuration: cfg)
        web.setValue(false, forKey: "drawsBackground")
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self

        var origin = defaultOrigin()
        if let s = UserDefaults.standard.string(forKey: kFrame) { origin = NSPointFromString(s) }

        window = NSWindow(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.contentView = web
        window.delegate = self
        if showFloating { window.orderFront(nil) }

        let html = Bundle.main.url(forResource: "index", withExtension: "html")!
        web.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
        // one-off request (e.g. from the installer): turn on "open at login"
        if UserDefaults.standard.bool(forKey: "limit-meter-login-request") {
            UserDefaults.standard.removeObject(forKey: "limit-meter-login-request")
            try? SMAppService.mainApp.register()
        }
        buildMenu()
        ReleaseCheck.start()
    }

    func webView(_ w: WKWebView, didFinish nav: WKNavigation!) {
        applyLayout()
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.refresh()
            self?.checkForUpdate()
        }
        watchFiles()
        checkForUpdate()
    }

    /// Refresh right away when Claude Code or Codex write new limits.
    func watchFiles() {
        guard stream == nil else { return }
        if let dir = sharedDir { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let paths = ([".claude", ".codex"].map { home.appendingPathComponent($0).path } + [sharedDir?.path].compactMap { $0 })
            .filter { FileManager.default.fileExists(atPath: $0) }
        guard !paths.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, eventPaths, _, _ in
            let me = Unmanaged<App>.fromOpaque(info!).takeUnretainedValue()
            let changed = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
            if changed.contains(where: { $0.hasSuffix("/limit-meter.json") || $0.hasSuffix("/shared/claude.json") || $0.hasSuffix("/shared/codex.json")
                                         || ($0.contains("/.codex/sessions/") && $0.hasSuffix(".jsonl")) }) {
                me.scheduleRefresh()
            }
        }
        stream = FSEventStreamCreate(nil, cb, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents))
        if let st = stream { FSEventStreamSetDispatchQueue(st, .main); FSEventStreamStart(st) }
    }

    func scheduleRefresh() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.pending = false; self.refresh() }
    }

    /// If the shared build (e.g. in Dropbox) is newer, reinstall it and restart.
    func checkForUpdate() {
        guard let src = sourcePath() else { return }
        let srcApp = Bundle(path: src + "/Limit Meter.app")
        let installer = src + "/Install.command"
        guard buildNumber(srcApp) > buildNumber(Bundle.main), FileManager.default.fileExists(atPath: installer) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = [installer]
        try? p.run()
        NSApp.terminate(nil)
    }

    @objc func connectClaude() {
        var s = readSettings()
        if let cur = (s["statusLine"] as? [String: Any])?["command"] as? String,
           !cur.contains("statusline.sh") || !(cur.lowercased().contains("limit")) {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Claude Code already has its own status line"
            a.informativeText = "Replace it with the Limit Meter status line? The original settings are backed up to settings.json.bak-limit-meter." + "\n\n\(cur)"
            a.addButton(withTitle: "Replace"); a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bak = settingsURL.appendingPathExtension("bak-limit-meter")
        if fm.fileExists(atPath: settingsURL.path), !fm.fileExists(atPath: bak.path) { try? fm.copyItem(at: settingsURL, to: bak) }
        s["statusLine"] = ["type": "command", "command": statuslineCommand]
        if let d = try? JSONSerialization.data(withJSONObject: s, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]) {
            try? d.write(to: settingsURL, options: .atomic)
        }
        status.menu = makeMenu()
    }

    /// From the menu: also run /usage right away, not only after 30 minutes.
    @objc func refreshNow() {
        refreshQueue.async { lastClaudeAPI = .distantPast }
        refresh()
    }

    @objc func refresh() {
        refreshQueue.async {
            let bars = normalized(merged("claude", local: claudeLocal()) + merged("codex", local: codexBars())
                                  + merged("antigravity", local: antigravityBars()))
            guard let d = try? JSONSerialization.data(withJSONObject: bars), let s = String(data: d, encoding: .utf8) else { return }
            DispatchQueue.main.async { self.web.evaluateJavaScript("setData(\(s))") }
            writeWidgetData(bars)
        }
    }

    func buildMenu() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "chart.bar.fill", accessibilityDescription: "Limit Meter")
        status.menu = makeMenu()
    }

    /// Same menu for right-click on the widget and for the menu bar icon (like native widgets).
    func makeMenu() -> NSMenu {
        let m = NSMenu()
        func header(_ t: String) { let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""); i.isEnabled = false; m.addItem(i) }
        func item(_ t: String, _ a: Selector, _ obj: String? = nil, on: Bool = false) {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: "")
            i.target = self; i.representedObject = obj; i.state = on ? .on : .off
            m.addItem(i)
        }
        m.autoenablesItems = false
        header("Size")
        for s in sizes { item(s.title, #selector(pickSize), s.id, on: s.id == sizeId) }
        m.addItem(.separator())
        header("Show")
        for b in barIds { item(b.title, #selector(toggleBar), b.id, on: !hiddenBars.contains(b.id)) }
        m.addItem(.separator())
        item("Floating window on desktop", #selector(toggleFloating), on: showFloating)
        item("Refresh data", #selector(refreshNow))
        item("Move widget back", #selector(resetPosition))
        if claudeConnected() {
            let i = NSMenuItem(title: "Claude Code connected", action: nil, keyEquivalent: ""); i.state = .on; i.isEnabled = false
            m.addItem(i)
        } else {
            item("Connect Claude Code…", #selector(connectClaude))
        }
        item("Open at login", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        m.addItem(.separator())
        m.addItem(withTitle: "Quit Limit Meter", action: #selector(NSApp.terminate(_:)), keyEquivalent: "")
        return m
    }

    func showContextMenu(_ event: NSEvent) {
        NSMenu.popUpContextMenu(makeMenu(), with: event, for: web)
    }

    /// keep the top-left corner where it is
    func resizeWindow() {
        let top = window.frame.maxY
        window.setFrame(NSRect(x: window.frame.minX, y: top - size.height, width: size.width, height: size.height), display: true)
    }

    @objc func pickSize(_ item: NSMenuItem) {
        sizeId = item.representedObject as! String
        resizeWindow()
        applyLayout()
        status.menu = makeMenu()
    }

    @objc func toggleBar(_ item: NSMenuItem) {
        let id = item.representedObject as! String
        var h = hiddenBars
        if let i = h.firstIndex(of: id) { h.remove(at: i) }
        else if h.count < barIds.count - 1 { h.append(id) }   // keep at least one bar
        hiddenBars = h
        resizeWindow()
        applyLayout()
        refresh()
        status.menu = makeMenu()
    }

    func applyLayout() {
        let hidden = hiddenBars.map { "\"\($0)\"" }.joined(separator: ",")
        web.evaluateJavaScript("setLayout('\(sizeId)', [\(hidden)])")
    }

    var showFloating: Bool {
        get { UserDefaults.standard.object(forKey: "limit-meter-floating") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "limit-meter-floating") }
    }

    /// Off = only the native widget from the Edit Widgets gallery (the app keeps feeding it data).
    @objc func toggleFloating() {
        showFloating.toggle()
        if showFloating { window.orderFront(nil) } else { window.orderOut(nil) }
        status.menu = makeMenu()
    }

    @objc func resetPosition() {
        window.setFrameOrigin(defaultOrigin())
        UserDefaults.standard.removeObject(forKey: kFrame)
    }

    @objc func toggleLogin(_ item: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSSound.beep() }
        status.menu = makeMenu()
    }

    func windowDidMove(_ n: Notification) {
        UserDefaults.standard.set(NSStringFromPoint(window.frame.origin), forKey: kFrame)
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
