import SwiftUI
import LumenCore
import LumenDesign

// MARK: - Coverage Spectrum (the signature element)

/// One outlet's place in a story's coverage.
struct CoverageBand: Identifiable, Hashable {
    let publisherID: String
    let name: String
    /// Wire copy (e.g. a syndicated agency report) rather than the outlet's own reporting.
    let isWire: Bool
    let index: Int
    var id: String { publisherID }
}

extension AppModel {
    /// Outlets covering a story, earliest first, so the first band is whoever broke it.
    func coverage(of story: Story) -> [CoverageBand] {
        var seen = Set<String>()
        var out: [CoverageBand] = []
        for a in articles(of: story).sorted(by: { $0.publishedAt < $1.publishedAt }) where !seen.contains(a.publisherID) {
            seen.insert(a.publisherID)
            out.append(CoverageBand(publisherID: a.publisherID, name: publisherName(a.publisherID),
                                    isWire: publishers[a.publisherID]?.ownership == .wireService, index: out.count))
        }
        // Outlets the cluster knows about but whose articles were trimmed from memory still count.
        for id in story.publisherIDs.sorted() where !seen.contains(id) {
            out.append(CoverageBand(publisherID: id, name: publisherName(id),
                                    isWire: publishers[id]?.ownership == .wireService, index: out.count))
        }
        return out
    }
}

/// A row of coloured bands, one per outlet. Bands sweep in from the left, one after another,
/// whenever `reveal` flips to true: the app's single orchestrated motion moment. Wire copies are
/// drawn faint so independent reporting reads at a glance.
struct CoverageSpectrum: View {
    let bands: [CoverageBand]
    var height: CGFloat = 6
    var maxBands = 8
    var reveal = true
    var showsLabel = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    private var visible: [CoverageBand] { Array(bands.prefix(maxBands)) }
    private var independent: Int { bands.filter { !$0.isWire }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.sm) {
            HStack(spacing: 3) {
                ForEach(visible) { band in
                    Capsule()
                        .fill(Theme.spectrum(band.index).opacity(band.isWire ? 0.35 : 1))
                        .frame(height: height)
                        .scaleEffect(x: shown ? 1 : 0.001, anchor: .leading)
                        .animation(reduceMotion ? nil :
                                    Animation.spring(response: Tokens.Motion.sweep.response, dampingFraction: Tokens.Motion.sweep.dampingFraction)
                                    .delay(Double(band.index) * Tokens.Motion.sweepStagger), value: shown)
                }
                if bands.isEmpty {
                    Capsule().fill(Theme.hairline).frame(height: height)
                }
            }
            if showsLabel {
                Text(label).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                    .contentTransition(.numericText())
            }
        }
        .onAppear { if reveal { shown = true } }
        .onChange(of: reveal) { _, now in
            if now { shown = false; Task { @MainActor in shown = true } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private var label: String {
        switch bands.count {
        case 0: return "Waiting for the first report"
        case 1: return "Reported by 1 outlet so far"
        default:
            let wire = bands.count - independent
            return wire > 0 ? "Reported by \(bands.count) outlets, \(wire) using wire copy"
                            : "Reported by \(bands.count) outlets"
        }
    }
}

// MARK: - Small pieces

/// Topic in its colour with a leading dot, then when it was updated. Sentence case, no caps.
struct StoryTagRow: View {
    let topic: Topic?
    let updated: Date
    var isDeveloping = false
    var body: some View {
        HStack(spacing: Tokens.Space.sm) {
            if let topic {
                HStack(spacing: 6) {
                    Circle().fill(Theme.topic(topic)).frame(width: 7, height: 7)
                    Text(topic.displayName).foregroundStyle(Theme.topic(topic))
                }
            }
            if isDeveloping {
                Label("Developing", systemImage: "dot.radiowaves.left.and.right")
                    .foregroundStyle(Theme.claim(.developing).color)
                    .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !TestMode.isOn)
            }
            Text(updated, format: .relative(presentation: .named)).foregroundStyle(Theme.inkTertiary)
        }
        .textStyle(Tokens.Typography.tag)
        .lineLimit(1)
    }
}

/// Sentence-case section heading used in long screens.
struct SectionTitle: View {
    let text: String
    var detail: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(text).textStyle(Tokens.Typography.headlineSm).foregroundStyle(Theme.ink)
            if let detail { Text(detail).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary) }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// "Step 2 of 3" as capsules. Only for real sequences (onboarding, Catch me up deck).
struct StepIndicator: View {
    let count: Int
    let current: Int
    var activeColor: Color = Theme.ink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<max(count, 0), id: \.self) { i in
                Capsule()
                    .fill(i < current ? Theme.ink.opacity(0.55) : (i == current ? activeColor : Theme.hairline))
                    .frame(width: count > 6 ? nil : (i == current ? 22 : 8), height: 5)
                    .frame(maxWidth: count > 6 ? .infinity : nil)
            }
        }
        .animation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion), value: current)
        .accessibilityElement()
        .accessibilityLabel("Step \(min(current + 1, count)) of \(count)")
    }
}

/// Confirmation burst for double-tap (save): a ring and eight rays around the symbol.
/// Celebratory only; the haptic and the VoiceOver announcement carry the meaning.
struct SparkBurst: View {
    let trigger: Int
    var symbol = "bookmark.fill"
    var color: Color = Theme.accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var t: CGFloat = 1

    var body: some View {
        ZStack {
            Circle().strokeBorder(color, lineWidth: 3 * (1 - t) + 0.5)
                .frame(width: 40 + 120 * t, height: 40 + 120 * t)
                .opacity(Double(1 - t))
            ForEach(0..<8, id: \.self) { i in
                Capsule().fill(color)
                    .frame(width: 4, height: 14)
                    .offset(y: -(30 + 60 * t))
                    .rotationEffect(.degrees(Double(i) * 45))
                    .opacity(Double(1 - t))
            }
            Image(systemName: symbol)
                .font(.system(size: 56, weight: .semibold))
                .foregroundStyle(color)
                .shadow(color: Theme.ink.opacity(0.25), radius: 10)
                .scaleEffect(t < 1 ? 1 + 0.15 * sin(t * .pi) : 0.2)
                .opacity(t < 1 ? 1 : 0)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: trigger) {
            if reduceMotion { return }
            t = 0
            withAnimation(.easeOut(duration: 0.7)) { t = 1 }
        }
    }
}

enum Flag {
    /// Regional indicator emoji for an ISO 3166-1 alpha-2 code, e.g. "IN" -> 🇮🇳.
    static func emoji(_ code: String) -> String {
        var out = ""
        for u in code.uppercased().unicodeScalars {
            if let flag = UnicodeScalar(127397 + u.value) { out.unicodeScalars.append(flag) }
        }
        return out
    }
}
