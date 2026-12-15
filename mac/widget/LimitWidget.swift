import WidgetKit
import SwiftUI

// Native macOS widget (Edit Widgets gallery). It runs sandboxed, so it only reads the
// file the Limit Meter app writes: ~/Library/Application Support/LimitMeter/bars.json

let isCS = (Locale.preferredLanguages.first ?? "en").lowercased().hasPrefix("cs")
func L(_ en: String, _ cs: String) -> String { isCS ? cs : en }

struct Bar: Decodable, Hashable {
    let id: String
    let name: String
    let short: String
    let pct: Double?
    let resetAt: Double?   // ms since 1970
}

struct Style {
    let fill: Color, track: Color, textFill: Color, textTrack: Color, reset: Color, symbol: String, iconBg: Color?
}

func hex(_ v: UInt32) -> Color {
    Color(.sRGB, red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
}

func style(_ id: String) -> Style {
    switch id {
    case let s where s.hasPrefix("claude"):
        return Style(fill: hex(0xd9694a), track: hex(0x3b221b), textFill: hex(0x1a0c07), textTrack: hex(0xf3d2c7), reset: hex(0xe8a28c), symbol: "asterisk", iconBg: nil)
    case let s where s.hasPrefix("codex"):
        return Style(fill: .white, track: hex(0x3a3a3c), textFill: .black, textTrack: .white, reset: .white, symbol: "circle.hexagongrid", iconBg: .black)
    default:
        return Style(fill: hex(0x2f49e6), track: hex(0x1a2152), textFill: .white, textTrack: .white, reset: hex(0x8f9cf2), symbol: "sparkle", iconBg: nil)
    }
}

func realHome() -> String {
    if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
    return NSHomeDirectory()
}

func loadBars() -> [Bar] {
    let url = URL(fileURLWithPath: realHome() + "/Library/Application Support/LimitMeter/bars.json")
    guard let d = try? Data(contentsOf: url), let bars = try? JSONDecoder().decode([Bar].self, from: d) else { return [] }
    return bars
}

func fmt(_ ms: Double, from now: Date) -> String {
    let s = ms / 1000 - now.timeIntervalSince1970
    if s <= 0 { return L("now", "teď") }
    let m = Int((s / 60).rounded())
    if m < 60 { return "\(m)m" }
    let h = Int((Double(m) / 60).rounded())
    if h < 24 { return "\(h)h" }
    return "\(Int((Double(h) / 24).rounded()))d"
}

// MARK: timeline

struct Entry: TimelineEntry {
    let date: Date
    let bars: [Bar]
}

struct Provider: TimelineProvider {
    static let sample = [
        Bar(id: "claude-5h", name: "Claude · 5 h", short: "5 h", pct: 39, resetAt: (Date().timeIntervalSince1970 + 7200) * 1000),
        Bar(id: "codex-7d", name: L("Codex · week", "Codex · týden"), short: L("week", "týden"), pct: 12, resetAt: (Date().timeIntervalSince1970 + 86400 * 5) * 1000),
        Bar(id: "agy-gemini", name: "Antigravity · Gemini", short: "Gemini", pct: 4, resetAt: (Date().timeIntervalSince1970 + 86400 * 6) * 1000),
    ]
    func placeholder(in context: Context) -> Entry { Entry(date: Date(), bars: Self.sample) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        let b = loadBars()
        completion(Entry(date: Date(), bars: b.isEmpty ? Self.sample : b))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let bars = loadBars(), now = Date()
        // re-render every 10 minutes so the countdowns stay right; the app reloads us on new data
        let entries = (0..<12).map { i -> Entry in
            let t = now.addingTimeInterval(Double(i) * 600)
            let b = bars.map { b -> Bar in
                if let r = b.resetAt, r / 1000 < t.timeIntervalSince1970 {
                    return Bar(id: b.id, name: b.name, short: b.short, pct: 0, resetAt: nil)
                }
                return b
            }
            return Entry(date: t, bars: b)
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

// MARK: views

struct Metrics {
    let pct: CGFloat, name: CGFloat, reset: CGFloat, icon: CGFloat, radius: CGFloat, gap: CGFloat, short: Bool
    static func of(_ f: WidgetFamily) -> Metrics {
        switch f {
        case .systemSmall: return Metrics(pct: 13, name: 10, reset: 12, icon: 11, radius: 8, gap: 4, short: true)
        case .systemLarge: return Metrics(pct: 22, name: 12, reset: 20, icon: 18, radius: 15, gap: 7, short: false)
        default:           return Metrics(pct: 16, name: 11, reset: 15, icon: 13, radius: 11, gap: 5, short: false)
        }
    }
}

struct RowText: View {
    let bar: Bar, m: Metrics, color: Color, resetColor: Color, now: Date
    var body: some View {
        let st = style(bar.id)
        HStack(spacing: 6) {
            Image(systemName: st.symbol)
                .font(.system(size: m.icon, weight: .bold))
                .foregroundStyle(st.iconBg == nil ? color : .white)
                .frame(width: m.icon + 7, height: m.icon + 7)
                .background(RoundedRectangle(cornerRadius: 5).fill(st.iconBg ?? .clear))
            Text(bar.pct.map { "\(Int($0.rounded()))%" } ?? "—")
                .font(.system(size: m.pct, weight: .bold, design: .rounded)).monospacedDigit()
                .frame(minWidth: m.pct * 2.3, alignment: .leading)
            Text(m.short ? bar.short : bar.name)
                .font(.system(size: m.name, weight: .semibold, design: .rounded)).opacity(0.7).lineLimit(1)
            Spacer(minLength: 2)
            Text(bar.resetAt.map { fmt($0, from: now) } ?? (bar.pct == nil ? "…" : ""))
                .font(.system(size: m.reset, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(resetColor)
        }
        .foregroundStyle(color)
        .padding(.leading, 4).padding(.trailing, 9)
    }
}

struct Row: View {
    let bar: Bar, m: Metrics, now: Date
    var body: some View {
        let st = style(bar.id)
        GeometryReader { g in
            let w = g.size.width * CGFloat(min(100, max(0, bar.pct ?? 0))) / 100
            ZStack(alignment: .leading) {
                Rectangle().fill(st.track)
                Rectangle().fill(st.fill).frame(width: w)
                RowText(bar: bar, m: m, color: st.textTrack, resetColor: st.reset, now: now)
                RowText(bar: bar, m: m, color: st.textFill, resetColor: st.textFill, now: now)
                    .mask(alignment: .leading) { Rectangle().frame(width: w) }
            }
            .clipShape(RoundedRectangle(cornerRadius: m.radius, style: .continuous))
        }
    }
}

struct LimitView: View {
    @Environment(\.widgetFamily) var family
    let entry: Entry
    var body: some View {
        let m = Metrics.of(family)
        Group {
            if entry.bars.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "chart.bar.fill").font(.title2)
                    Text(L("Open the Limit Meter app", "Spusť aplikaci Limit Meter")).font(.caption).multilineTextAlignment(.center)
                }.foregroundStyle(.secondary)
            } else {
                VStack(spacing: m.gap) {
                    ForEach(entry.bars, id: \.self) { Row(bar: $0, m: m, now: entry.date) }
                }
                .padding(family == .systemLarge ? 16 : family == .systemSmall ? 12 : 13)
            }
        }
        .containerBackground(for: .widget) { Color(.sRGB, red: 0.086, green: 0.086, blue: 0.094) }
    }
}

struct LimitWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LimitMeter", provider: Provider()) { LimitView(entry: $0) }
            .configurationDisplayName("Limit Meter")
            .description(L("Usage limits of Claude, Codex and Antigravity.", "Využití limitů Claude, Codex a Antigravity."))
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}

@main
struct LimitWidgetBundle: WidgetBundle {
    var body: some Widget { LimitWidget() }
}
