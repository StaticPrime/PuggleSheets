import AppKit
import SwiftUI

/// PuggleSheets's glass: Liquid Glass on macOS 26 and later, and frosted glass (a system material with a lit edge)
/// before that. It's for the window around the grid, its controls and what floats over it; the grid, and whatever is
/// read or typed, stays on solid surfaces. With Reduce Transparency on, the system makes it all solid.
enum GlassLook {
    /// Whether this is Liquid Glass. `-PSFrostedGlass YES` shows a debug build as earlier versions of macOS do.
    static var isLiquid: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "PSFrostedGlass") { return false }
        #endif
        if #available(macOS 26.0, *) { return true }
        return false
    }
}

extension View {
    /// A pane of glass behind a control or a floating note, in a shape. `tint` colors it, `interactive` glass answers
    /// the pointer where it's Liquid Glass, and `isOn` false leaves it out without making the view a different one.
    /// A window that isn't in front loses Liquid Glass's tint, so nothing that has to be read counts on it: give that
    /// a fill of its own over the glass.
    @ViewBuilder func glass(in shape: some InsettableShape, tint: Color? = nil, interactive: Bool = false,
                            isOn: Bool = true) -> some View {
        if #available(macOS 26.0, *), GlassLook.isLiquid {
            glassEffect(isOn ? .regular.tint(tint).interactive(interactive) : .identity, in: shape)
        } else {
            background {
                if isOn {
                    ZStack {
                        shape.fill(.regularMaterial)
                        if let tint { shape.fill(tint.opacity(0.85)) }
                        shape.strokeBorder(.white.opacity(0.3), lineWidth: 0.5)
                    }
                    .compositingGroup()
                    .shadow(color: .black.opacity(0.12), radius: 5, y: 1.5)
                }
            }
        }
    }

    /// A card floating over the grid (a note, a comment, the find box): glass with a nearly solid fill, so what it says
    /// reads over the cells behind it, whether or not the window is in front.
    func glassCard(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(shape.fill(Color.white.opacity(0.82)))
            .glass(in: shape)
            .overlay(shape.strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5).allowsHitTesting(false))
            .background(shape.fill(Color.white.opacity(0.5)).shadow(color: .black.opacity(0.22), radius: 6, y: 2))
    }
}

/// What a window is made of: what's behind it shows through, softened, under a wash of the window's own color.
struct WindowBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency

    var body: some View {
        if reducesTransparency {
            Color(nsColor: Theme.canvas)
        } else {
            BehindWindowBlur().overlay(Color(nsColor: Theme.canvas).opacity(0.55))
        }
    }
}

private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
