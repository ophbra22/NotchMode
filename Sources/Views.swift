import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Root

struct NotchRootView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var awake: KeepAwake
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var ui: NotchUIState
    let geo: NotchGeometry

    var body: some View {
        let open = ui.expanded
        let rect = geo.shapeRect(expanded: open)
        ZStack(alignment: .topLeading) {
            Color.clear
            notchBody(open: open)
                .frame(width: rect.width, height: rect.height, alignment: .top)
                .padding(.leading, geo.shapeX)
            popoverLayer(shapeBottom: rect.maxY)
        }
        .frame(width: geo.panelSize.width, height: geo.panelSize.height, alignment: .topLeading)
        .coordinateSpace(name: "root")
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: open)
        .animation(.easeOut(duration: 0.15), value: ui.hovered)
        .animation(.easeInOut(duration: 0.25), value: awake.isOn)
    }

    private func notchBody(open: Bool) -> some View {
        let radius: CGFloat = open ? 20 : 11
        return ZStack(alignment: .top) {
            NotchShape(bottomRadius: radius)
                .fill(Color.black)
                .shadow(color: awake.isOn ? Color.red.opacity(0.9) : .clear, radius: awake.isOn ? 8 : 0)
            if awake.isOn {
                NotchShape(bottomRadius: radius, closed: false)
                    .stroke(Color(red: 1, green: 0.22, blue: 0.2), lineWidth: 1.6)
            }
            VStack(spacing: 0) {
                topRow.frame(height: geo.barHeight)
                if open {
                    ShelfRow(shelf: shelf, ui: ui)
                        .frame(height: geo.shelfHeight)
                        .transition(.opacity)
                }
            }
        }
    }

    private var topRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                AwakeButton(awake: awake).itemFrame("awake", ui: ui)
                ProviderChip(id: .codex, state: store.states[.codex]).itemFrame("codex", ui: ui)
                ProviderChip(id: .claude, state: store.states[.claude]).itemFrame("claude", ui: ui)
                Spacer(minLength: 0)
            }
            .padding(.leading, 14)
            .frame(width: geo.wing)

            Color.clear.frame(width: geo.notchWidth)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                ProviderChip(id: .antigravity, state: store.states[.antigravity]).itemFrame("antigravity", ui: ui)
            }
            .padding(.trailing, 14)
            .frame(width: geo.wing)
        }
    }

    @ViewBuilder
    private func popoverLayer(shapeBottom: CGFloat) -> some View {
        if let id = ui.hovered, let f = ui.itemFrames[id] {
            let cardW: CGFloat = 256
            let x = min(max(f.midX - cardW / 2, 8), geo.panelSize.width - cardW - 8)
            VStack(spacing: 0) {
                Triangle()
                    .fill(Color(white: 0.12))
                    .frame(width: 14, height: 7)
                    .padding(.leading, max(10, min(cardW - 24, f.midX - x - 7)))
                    .frame(width: cardW, alignment: .leading)
                card(for: id).frame(width: cardW)
            }
            .frame(width: cardW)
            .padding(.leading, x)
            .padding(.top, shapeBottom + 3)
            .transition(.opacity)
            .id(id)
        }
    }

    @ViewBuilder
    private func card(for id: String) -> some View {
        if id == "awake" {
            AwakeCard(awake: awake)
        } else if let pid = ProviderID(rawValue: id) {
            UsageCard(id: pid, state: store.states[pid])
        }
    }
}

// MARK: - Shapes

struct NotchShape: Shape {
    var bottomRadius: CGFloat
    var topRadius: CGFloat = 6
    var closed: Bool = true

    var animatableData: CGFloat {
        get { bottomRadius }
        set { bottomRadius = newValue }
    }

    func path(in r: CGRect) -> Path {
        let t = topRadius
        let b = min(bottomRadius, (r.height - t) * 0.9)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        if closed { p.closeSubpath() }
        return p
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Bar items

func usageColor(_ p: Double) -> Color {
    if p >= 85 { return Color(red: 1, green: 0.3, blue: 0.25) }
    if p >= 60 { return Color(red: 1, green: 0.62, blue: 0.1) }
    return Color(red: 0.2, green: 0.84, blue: 0.35)
}

extension View {
    func itemFrame(_ id: String, ui: NotchUIState) -> some View {
        background {
            GeometryReader { g in
                let f = g.frame(in: .named("root"))
                Color.clear
                    .onAppear { ui.itemFrames[id] = f }
                    .onChange(of: f) { _, n in ui.itemFrames[id] = n }
            }
        }
    }

    func cardStyle() -> some View {
        self
            .foregroundColor(.white)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.12)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))
            .environment(\.layoutDirection, .rightToLeft)
    }
}

struct AppIconView: View {
    let id: ProviderID
    let size: CGFloat
    var body: some View {
        if let img = AppIcons.icon(for: id) {
            Image(nsImage: img).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: id.symbol)
                .font(.system(size: size * 0.62, weight: .bold))
                .foregroundColor(Color(red: 0.95, green: 0.88, blue: 0.8))
                .frame(width: size, height: size)
        }
    }
}

struct UsageRing: View {
    let id: ProviderID
    let percent: Double?
    let dim: Bool

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.16), lineWidth: 2.2)
            if let p = percent {
                Circle()
                    .trim(from: 0, to: CGFloat(max(0.02, min(1, p / 100))))
                    .stroke(usageColor(p), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            AppIconView(id: id, size: 13)
        }
        .frame(width: 21, height: 21)
        .opacity(dim ? 0.5 : 1)
    }
}

struct ProviderChip: View {
    let id: ProviderID
    let state: ProviderState?

    var body: some View {
        let w = state?.ring
        let pct = w?.percent()
        HStack(spacing: 4) {
            UsageRing(id: id, percent: pct, dim: (state?.stale ?? false) || w == nil)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: pct.map { "\(Int($0.rounded()))%" } ?? "–")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                if let r = w?.resetsAt, r > Date() {
                    HStack(spacing: 1) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 6, weight: .bold))
                        Text(verbatim: Fmt.short(until: r)).font(.system(size: 8, weight: .medium))
                    }
                    .foregroundColor(.white.opacity(0.5))
                }
            }
            .fixedSize()
        }
    }
}

struct AwakeButton: View {
    @ObservedObject var awake: KeepAwake

    var body: some View {
        Button(action: { awake.toggle() }) {
            ZStack {
                Circle()
                    .fill(awake.isOn ? Color(red: 1, green: 0.25, blue: 0.22).opacity(awake.offArmed ? 0.45 : 1) : Color.clear)
                    .frame(width: 21, height: 21)
                if awake.offArmed {
                    Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.5).frame(width: 21, height: 21)
                }
                Image(systemName: "cup.and.saucer.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(awake.isOn ? .white : Color(red: 0.95, green: 0.88, blue: 0.8))
            }
            .frame(width: 21, height: 21)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Cards

struct UsageCard: View {
    let id: ProviderID
    let state: ProviderState?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                AppIconView(id: id, size: 16)
                Text(verbatim: "שימוש ב-\(id.title)").font(.system(size: 13, weight: .bold))
                Spacer(minLength: 0)
            }
            if let s = state, !s.windows.isEmpty {
                ForEach(s.windows) { w in WindowRow(w: w) }
            }
            if let e = state?.error {
                Text(verbatim: e)
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 1, green: 0.65, blue: 0.3))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let n = state?.note {
                Text(verbatim: n).font(.system(size: 10)).foregroundColor(.white.opacity(0.45))
            }
            if let u = state?.updatedAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(verbatim: Fmt.updated(u, now: ctx.date))
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.45))
                }
            }
        }
        .cardStyle()
    }
}

struct WindowRow: View {
    let w: UsageWindow

    var body: some View {
        let pct = w.percent()
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(verbatim: w.label).font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 4)
                if let r = w.resetsAt, r > Date() {
                    Text(verbatim: Fmt.resetLong(r)).font(.system(size: 10)).foregroundColor(.white.opacity(0.55))
                }
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule()
                        .fill(usageColor(pct))
                        .frame(width: max(5, g.size.width * CGFloat(pct / 100)))
                }
            }
            .frame(height: 5)
            Text(verbatim: "\(Int(pct.rounded()))% בשימוש").font(.system(size: 11, weight: .medium))
        }
    }
}

struct AwakeCard: View {
    @ObservedObject var awake: KeepAwake

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(awake.isOn ? Color.red : Color.gray).frame(width: 7, height: 7)
                Text(verbatim: awake.isOn ? "המק נשאר ער" : "המק יכול להירדם").font(.system(size: 13, weight: .bold))
                Spacer(minLength: 0)
            }
            Text(verbatim: awake.isOn
                 ? (awake.offArmed
                    ? "לחץ שוב כדי לכבות — אחרת הכפתור יישאר דלוק."
                    : "הסוכנים ממשיכים לעבוד גם כשהמכסה סגור, גם על סוללה. לכיבוי: שתי לחיצות.")
                 : "לחיצה תשאיר את המק ער, גם עם מכסה סגור ועל סוללה, כדי שהסוכנים ימשיכו לעבוד.")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            if awake.isOn {
                Text(verbatim: "ייכבה לבד אם הסוללה תרד ל-\(KeepAwake.lowBattery)%")
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.45))
            }
            if let m = awake.message {
                Text(verbatim: m)
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 1, green: 0.65, blue: 0.3))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardStyle()
    }
}

// MARK: - Shelf

struct ShelfRow: View {
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var ui: NotchUIState
    private let maxVisible = 6

    var body: some View {
        HStack(spacing: 8) {
            if shelf.items.isEmpty {
                Spacer()
                VStack(spacing: 4) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 17))
                    Text(verbatim: "גררו לכאן קבצים כדי להחזיק אותם בצד").font(.system(size: 11))
                }
                .foregroundColor(.white.opacity(ui.dropTargeted ? 0.95 : 0.45))
                Spacer()
            } else {
                Spacer(minLength: 0)
                let visible = Array(shelf.items.suffix(maxVisible))
                let extra = shelf.items.count - visible.count
                if extra > 0 {
                    Text(verbatim: "+\(extra)")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.6))
                }
                ForEach(visible, id: \.self) { u in
                    ShelfItem(url: u, shelf: shelf, ui: ui)
                }
                VStack(spacing: 5) {
                    AllButton(shelf: shelf, ui: ui)
                    Button(action: { shelf.clear() }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white.opacity(0.6))
                            .frame(width: 24, height: 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(ui.dropTargeted ? 0.35 : 0), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
        )
    }
}

struct ShelfItem: View {
    let url: URL
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var ui: NotchUIState

    var body: some View {
        VStack(spacing: 3) {
            Image(nsImage: FileIcons.icon(url))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 38, height: 38)
            Text(verbatim: url.lastPathComponent)
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 62)
        }
        .frame(width: 64, height: 60)
        .overlay(
            DragSource(urls: { [url] },
                       onStart: { ui.draggingOut = true },
                       onEnd: { _ in ui.draggingOut = false; shelf.prune() },
                       onDoubleClick: { NSWorkspace.shared.open(url) })
        )
        .help(url.path)
    }
}

struct AllButton: View {
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var ui: NotchUIState

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: "square.stack.3d.up.fill").font(.system(size: 13))
            Text(verbatim: "הכל").font(.system(size: 9, weight: .bold))
        }
        .foregroundColor(.white.opacity(0.85))
        .frame(width: 38, height: 38)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.1)))
        .overlay(
            DragSource(urls: { shelf.items },
                       onStart: { ui.draggingOut = true },
                       onEnd: { _ in ui.draggingOut = false; shelf.prune() })
        )
    }
}

// MARK: - Formatting

enum Fmt {
    static let days = ["א", "ב", "ג", "ד", "ה", "ו", "ש"]

    static func short(until d: Date, now: Date = Date()) -> String {
        let s = d.timeIntervalSince(now)
        if s <= 0 { return "עכשיו" }
        if s >= 2 * 86400 { return "\(Int(ceil(s / 86400))) י׳" }
        if s >= 3600 { return "\(Int(ceil(s / 3600))) ש׳" }
        return "\(max(1, Int(ceil(s / 60)))) ד׳"
    }

    static func resetLong(_ d: Date) -> String {
        let cal = Calendar.current
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"
        let t = tf.string(from: d)
        if cal.isDateInToday(d) { return "מתאפס היום ב-\(t)" }
        if cal.isDateInTomorrow(d) { return "מתאפס מחר ב-\(t)" }
        let wd = cal.component(.weekday, from: d)
        return "מתאפס ביום \(days[(wd - 1) % 7])׳ \(t)"
    }

    static func updated(_ d: Date, now: Date) -> String {
        let s = Int(now.timeIntervalSince(d))
        if s < 60 { return "עודכן לפני \(max(s, 1)) שנ׳" }
        if s < 3600 { return "עודכן לפני \(s / 60) דק׳" }
        if s < 86400 { return "עודכן לפני \(s / 3600) שע׳" }
        return "עודכן לפני \(s / 86400) ימים"
    }
}
