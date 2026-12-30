import SwiftUI

extension Color {
    static let karl = Color(red: 0.09, green: 0.49, blue: 0.34)   // Anruf's green: answer, your bubbles, switches
    static let answer = Color(red: 0.13, green: 0.66, blue: 0.36)
    static let hangUp = Color(red: 0.90, green: 0.22, blue: 0.21)
    static let good = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(red: 0.45, green: 0.87, blue: 0.62, alpha: 1) : NSColor(red: 0.05, green: 0.42, blue: 0.26, alpha: 1) })
    static let bad = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(red: 1, green: 0.6, blue: 0.56, alpha: 1) : NSColor(red: 0.74, green: 0.16, blue: 0.14, alpha: 1) })
}

/// Soft morning light behind the glass
struct Backdrop: View {
    @Environment(\.colorScheme) private var scheme
    private var colors: [Color] {
        let c: [(Double, Double, Double)] = scheme == .dark
            ? [(0.05, 0.13, 0.13), (0.07, 0.20, 0.19), (0.08, 0.14, 0.23), (0.06, 0.21, 0.17), (0.10, 0.27, 0.24), (0.15, 0.17, 0.29), (0.13, 0.12, 0.13), (0.23, 0.17, 0.15), (0.18, 0.13, 0.20)]
            : [(0.80, 0.93, 0.89), (0.74, 0.90, 0.90), (0.79, 0.88, 0.97), (0.85, 0.95, 0.86), (0.91, 0.96, 0.92), (0.87, 0.89, 0.98), (0.99, 0.94, 0.84), (0.99, 0.89, 0.83), (0.96, 0.88, 0.93)]
        return c.map { Color(red: $0.0, green: $0.1, blue: $0.2) }
    }
    var body: some View {
        MeshGradient(width: 3, height: 3, points: [[0, 0], [0.57, 0], [1, 0], [0, 0.53], [0.66, 0.59], [1, 0.56], [0, 1], [0.4, 1], [1, 1]], colors: colors).ignoresSafeArea()
    }
}

struct Face: View {
    var size: CGFloat
    static let image = Bundle.main.image(forResource: "karl.jpg") ?? NSImage()
    var body: some View {
        Image(nsImage: Self.image).resizable().interpolation(.high).frame(width: size, height: size).clipShape(.circle)
            .overlay(Circle().strokeBorder(.white.opacity(0.55), lineWidth: max(1, size / 48))).shadow(color: .black.opacity(0.16), radius: size / 10, y: size / 22).accessibilityHidden(true)
    }
}

/// Round glass button with its name below, like the Phone app.
struct PhoneButton: View {
    var title: String, icon: String, tint: Color?, size: CGFloat = 40, on = false, named = true
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                let fill = tint ?? (on ? .karl : nil)
                let symbol = Image(systemName: icon).font(.system(size: size * 0.4, weight: .medium)).contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(fill != nil ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)).frame(width: size, height: size)
                // Tinted glass turns grey in a background window, and that is where the phone rings: so colour goes under clear glass
                if let fill { symbol.background(fill.gradient, in: .circle).glassEffect(.clear.interactive(), in: .circle) } else { symbol.glassEffect(.regular.interactive(), in: .circle) }
                if named { Text(title).font(.caption).foregroundStyle(.secondary) }
            }.opacity(enabled ? 1 : 0.4)
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

/// The text with some of its words marked; neighbouring marked words become one mark
func marked(_ s: String, _ at: Set<Int>, _ style: (inout AttributedString) -> Void) -> AttributedString {
    var out = AttributedString()
    for (i, w) in Fix.words(s).enumerated() {
        if i > 0 { var gap = AttributedString(" "); if at.contains(i), at.contains(i - 1) { style(&gap) }; out += gap }
        var a = AttributedString(w); if at.contains(i) { style(&a) }; out += a
    }
    return out
}
/// Your own sentence, with the wrong words on red
func mistakes(_ s: String, _ fixes: [Fix]) -> Text { Text(marked(s, Fix.wrong(in: s, fixes)) { $0.backgroundColor = .hangUp.opacity(0.85) }) }

struct FixView: View {
    var fix: Fix
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let r = fix.rule, !r.isEmpty { Text(r).font(.headline) }
            FixLines(fix: fix)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(11).background(.background.opacity(0.62), in: .rect(cornerRadius: 14))
    }
}
/// Wrong, right, why
struct FixLines: View {
    var fix: Fix
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            let c = fix.changed
            Label { Text(marked(fix.said, c.wrong) { $0.foregroundColor = .bad; $0.backgroundColor = .bad.opacity(0.14); $0.strikethroughStyle = .single }).foregroundStyle(.secondary) } icon: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.bad) }
            Label { Text(marked(fix.better, c.new) { $0.foregroundColor = .good; $0.backgroundColor = .good.opacity(0.16); $0.inlinePresentationIntent = .stronglyEmphasized }) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.good) }
            Text(fix.why).font(.callout).foregroundStyle(.secondary)
        }
        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

struct Bubble: View {
    var text: Text, mine: Bool
    var body: some View {
        text.font(.system(size: 13)).lineSpacing(1).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(mine ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)).padding(.horizontal, 12).padding(.vertical, 7)
            .background(mine ? AnyShapeStyle(Color.karl.gradient) : AnyShapeStyle(.background.opacity(0.8)), in: UnevenRoundedRectangle(topLeadingRadius: 15, bottomLeadingRadius: mine ? 15 : 5, bottomTrailingRadius: mine ? 5 : 15, topTrailingRadius: 15))
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading).padding(mine ? .leading : .trailing, 40)
    }
}

struct ReviewView: View {
    var review: Review
    @State private var shown: Set<Int> = []
    @State private var open: Set<String> = []
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(review.summary).font(.title3).fixedSize(horizontal: false, vertical: true)
            if let s = review.seconds, let a = review.answers, let q = review.questions {
                HStack(spacing: 8) { number(Duration.seconds(s).formatted(.time(pattern: .minuteSecond)), "Dauer"); number("\(a)", a == 1 ? "Antwort" : "Antworten"); number("\(q)", q == 1 ? "Frage" : "Fragen") }
            }
            if let s = review.scores {
                part("So klang dein Deutsch", "chart.bar.fill", review.level.map { "≈ \($0)" }) {
                    bar("Grammatik", s.grammar); bar("Wortschatz", s.vocabulary); bar("Flüssigkeit", s.fluency); bar("Verstehen", s.understanding)
                    Text("Karl schätzt das nach dem Text. Deine Aussprache zählt nicht.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let m = review.mistakes, !m.isEmpty {
                part("Fehler", "exclamationmark.triangle.fill", "\(m.reduce(0) { $0 + $1.fixes.count })") {
                    ForEach(Array(m.enumerated()), id: \.offset) { i, m in
                        if i > 0 { Divider() }
                        Button { withAnimation(.snappy) { if open.remove(m.rule) == nil { open.insert(m.rule) } } } label: {
                            HStack { Text(m.rule).fontWeight(.medium); Spacer(); Text("\(m.fixes.count)-mal").foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(open.contains(m.rule) ? 90 : 0)) }.contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityHint("Zeigt die Fehler")
                        if open.contains(m.rule) { ForEach(m.fixes, id: \.self) { FixLines(fix: $0) } }
                    }
                }
            }
            if let n = review.natural, !n.isEmpty {
                part("Klingt natürlicher", "sparkles", "Kein Fehler") {
                    ForEach(Array(n.enumerated()), id: \.offset) { i, n in
                        if i > 0 { Divider() }
                        VStack(alignment: .leading, spacing: 3) { Text(n.said).foregroundStyle(.secondary); Text(n.better).fontWeight(.medium); Text(n.why).font(.callout).foregroundStyle(.secondary) }.fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            part("Das war gut", "hand.thumbsup.fill") { Text(review.went_well).fixedSize(horizontal: false, vertical: true) }
            if !review.practice.isEmpty {
                part("Üben", "pencil.line") {
                    ForEach(Array(review.practice.enumerated()), id: \.offset) { i, p in
                        if i > 0 { Divider() }
                        Button { withAnimation(.snappy) { _ = shown.insert(i) } } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(p.task)
                                if shown.contains(i) { Text(p.answer).fontWeight(.medium).foregroundStyle(Color.good) } else { Text("Lösung zeigen").font(.callout).foregroundStyle(.secondary) }
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                        }.buttonStyle(.plain)
                    }
                }
            }
            if !review.words.isEmpty {
                part("Wörter", "character.book.closed.fill") {
                    ForEach(Array(review.words.enumerated()), id: \.offset) { i, w in
                        if i > 0 { Divider() }
                        HStack(alignment: .firstTextBaseline) { Text(w.de).fontWeight(.medium); Spacer(); Text(w.meaning).foregroundStyle(.secondary).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true) }
                    }
                }
            }
        }.textSelection(.enabled)
    }
    private func number(_ n: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 1) { Text(n).font(.title3.weight(.semibold)).monospacedDigit(); Text(name).font(.caption).foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8).background(.background.opacity(0.62), in: .rect(cornerRadius: 14)).accessibilityElement(children: .combine)
    }
    private func bar(_ name: String, _ n: Int) -> some View {
        HStack(spacing: 10) {
            Text(name).frame(width: 82, alignment: .leading)
            Capsule().fill(.quaternary).frame(height: 5).overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(Color.good).frame(width: g.size.width * Double(n) / 100) } }
            Text("\(n)").monospacedDigit().fontWeight(.medium).frame(width: 26, alignment: .trailing)
        }.accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue("\(n) von 100")
    }
    private func part<C: View>(_ title: String, _ icon: String, _ right: String? = nil, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack { Label(title, systemImage: icon).font(.headline).foregroundStyle(Color.good); Spacer(); if let right { Text(right).font(.callout).foregroundStyle(.secondary) } }
            VStack(alignment: .leading, spacing: 10, content: c).frame(maxWidth: .infinity, alignment: .leading).padding(15).background(.background.opacity(0.62), in: .rect(cornerRadius: 18))
        }
    }
}

struct Toast: ViewModifier {
    var text: String?, bottom: CGFloat = 20
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let text { Text(text).padding(.horizontal, 18).padding(.vertical, 11).glassEffect(.regular, in: .capsule).padding(.horizontal, 20).padding(.bottom, bottom).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
    }
}
