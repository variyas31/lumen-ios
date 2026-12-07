import SwiftUI
import LumenCore
import LumenDesign

// Foldable support. All iPhone Duo-specific API use is confined to this file so the rest of the
// app depends only on `DevicePosture` + `LayoutPlan` from LumenCore (unit-tested).
//
// iOS 27.1 APIs used (verify names against the shipping SDK in Xcode 27.1; sourced from Apple's
// iPhone Duo developer material and early sample code, not compiled in this sandbox):
//   .onHingeChange { old, new in new.hinge?.angle / .status }
//   GeometryProxy.reservedRegions(kind: .division)   // crease, active only when partly folded
//   .toolbarVerticalBehavior(.automatic)              // vertical bars on outer / landscape inner

@MainActor @Observable
final class PostureModel {
    var posture: DevicePosture = .slab
    var foldFrame: CGRect?                 // crease rect in the root view's coordinate space
    var usesVerticalToolbar = false
    private var classifier = PostureClassifier()

    func update(hinge: HingeReading?, fold: CGRect?) {
        foldFrame = fold
        let axis: FoldAxis? = fold.map { $0.width >= $0.height ? .horizontal : .vertical }
        let next = classifier.update(hinge: hinge, foldAxis: axis)
        if next != posture { posture = next }
    }
}

/// Root container: measures the scene, tracks posture, and lays out primary/secondary content
/// according to `LayoutPlan`. Content never sits under the crease when partly folded.
struct AdaptiveContainer<Primary: View, Secondary: View, Controls: View>: View {
    @Environment(PostureModel.self) private var postureModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Each slot receives the plan, so content changes shape (pager vs. headline list), not just size.
    var primary: (LayoutPlan) -> Primary          // e.g. story pager (phone) or headline list (wide)
    var secondary: (LayoutPlan) -> Secondary      // e.g. the reader for the selected story
    var controls: (LayoutPlan) -> Controls        // e.g. audio + actions (tabletop bottom half)

    init(@ViewBuilder primary: @escaping (LayoutPlan) -> Primary, @ViewBuilder secondary: @escaping (LayoutPlan) -> Secondary,
         @ViewBuilder controls: @escaping (LayoutPlan) -> Controls) {
        self.primary = primary; self.secondary = secondary; self.controls = controls
    }

    var body: some View {
        GeometryReader { proxy in
            let plan = LayoutPlan.make(width: proxy.size.width, height: proxy.size.height,
                                       posture: postureModel.posture,
                                       usesVerticalToolbar: postureModel.usesVerticalToolbar)
            let fold = postureModel.foldFrame
            let clearance = Tokens.Layout.creaseClearance
            Group {
                switch plan.arrangement {
                case .singleColumn:
                    primary(plan)
                case .twoPane:
                    // Headline list + reader. The list is a scanning column (~1/3); the reader keeps
                    // the plan's reading measure and centres in what's left.
                    HStack(spacing: 0) {
                        primary(plan).frame(width: min(400, max(300, proxy.size.width * 0.34)))
                        Divider().overlay(Theme.hairline)
                        secondary(plan)
                            .frame(maxWidth: plan.readingColumnMaxWidth)
                            .frame(maxWidth: .infinity)
                    }
                case .splitAcrossFold:
                    // Book: one pane per page, gutter = crease width + clearance.
                    let foldX = fold?.midX ?? proxy.size.width / 2
                    let gutter = (fold?.width ?? 0) + clearance * 2
                    HStack(spacing: gutter) {
                        primary(plan).frame(width: max(0, foldX - gutter / 2))
                        secondary(plan).frame(maxWidth: plan.readingColumnMaxWidth).frame(maxWidth: .infinity)
                    }
                case .stackedAcrossFold:
                    // Tabletop: reading surface above the fold, controls below on the flat half.
                    let foldY = fold?.midY ?? proxy.size.height / 2
                    let gutter = (fold?.height ?? 0) + clearance * 2
                    VStack(spacing: gutter) {
                        secondary(plan).frame(maxWidth: plan.readingColumnMaxWidth).frame(maxWidth: .infinity)
                            .frame(height: max(0, foldY - gutter / 2))
                        controls(plan).frame(maxHeight: .infinity)
                    }
                }
            }
            .environment(\.layoutPlan, plan)
            .animation(Motion.spring(Tokens.Motion.smooth, reduceMotion: reduceMotion), value: plan)
            .modifier(DuoObservers(proxy: proxy))
        }
    }
}

/// Feeds hinge + crease into `PostureModel`. No-op before iOS 27.1 and on non-folding iPhones.
private struct DuoObservers: ViewModifier {
    @Environment(PostureModel.self) private var postureModel
    @Environment(\.horizontalSizeClass) private var hSize
    let proxy: GeometryProxy

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content
                .onHingeChange { _, new in
                    let reading = new.hinge.map { h -> HingeReading in
                        let status: HingeReading.Status = switch h.status {
                        case .closed: .closed
                        case .partiallyOpen: .partiallyOpen
                        default: .fullyOpen
                        }
                        return HingeReading(status: status, angleDegrees: h.angle.degrees)
                    }
                    let fold = proxy.reservedRegions(kind: .division).first(where: { $0.isActive })?.frame
                    postureModel.update(hinge: reading, fold: fold)
                }
                .onChange(of: proxy.size) {
                    // Regions arrive after layout; re-read on every size change (fold/unfold/rotate).
                    let fold = proxy.reservedRegions(kind: .division).first(where: { $0.isActive })?.frame
                    postureModel.foldFrame = fold
                }
        } else {
            content
        }
    }
}


extension EnvironmentValues {
    /// The current layout decision, for any view that needs to know whether it is the whole
    /// screen or one pane of several.
    @Entry var layoutPlan: LayoutPlan = LayoutPlan.make(width: 390, height: 844, posture: .slab, usesVerticalToolbar: false)
}

extension LayoutPlan {
    /// True when a reader pane is already on screen, so opening a story should select it there
    /// instead of covering everything with a sheet.
    var showsReaderPane: Bool { arrangement != .singleColumn }
}
