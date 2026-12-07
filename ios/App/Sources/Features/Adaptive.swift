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
    var primary: () -> Primary          // e.g. feed / story pager
    var secondary: () -> Secondary      // e.g. story detail, timeline
    var controls: () -> Controls        // e.g. audio + actions (tabletop bottom half)

    init(@ViewBuilder primary: @escaping () -> Primary, @ViewBuilder secondary: @escaping () -> Secondary,
         @ViewBuilder controls: @escaping () -> Controls) {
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
                    primary()
                case .twoPane:
                    HStack(spacing: 0) {
                        primary().frame(width: min(440, proxy.size.width * 0.42))
                        Divider().overlay(Theme.hairline)
                        secondary().frame(maxWidth: .infinity)
                    }
                case .splitAcrossFold:
                    // Book: one pane per page, gutter = crease width + clearance.
                    let foldX = fold?.midX ?? proxy.size.width / 2
                    let gutter = (fold?.width ?? 0) + clearance * 2
                    HStack(spacing: gutter) {
                        primary().frame(width: max(0, foldX - gutter / 2))
                        secondary().frame(maxWidth: .infinity)
                    }
                case .stackedAcrossFold:
                    // Tabletop: reading surface above the fold, controls below on the flat half.
                    let foldY = fold?.midY ?? proxy.size.height / 2
                    let gutter = (fold?.height ?? 0) + clearance * 2
                    VStack(spacing: gutter) {
                        secondary().frame(height: max(0, foldY - gutter / 2))
                        controls().frame(maxHeight: .infinity)
                    }
                }
            }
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
