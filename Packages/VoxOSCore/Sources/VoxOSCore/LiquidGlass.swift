import SwiftUI

/// macOS Tahoe's Liquid Glass, wrapped so every surface asks for it the same way. On macOS 26
/// this is the real `glassEffect`; on older systems it degrades to a material with the same shape,
/// so the layout never changes between the two.
extension View {
    /// A glass slab in the given shape. `tint` darkens or colours the glass; `interactive`
    /// lets it respond to hover and press like a control.
    @ViewBuilder
    public func liquidGlass<S: Shape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        clear: Bool = false
    ) -> some View {
        if #available(macOS 26.0, *) {
            // `glassEffect` shapes only the glass, not the content above it; a square gradient
            // or glow drawn as the view's background would otherwise poke past the corners.
            // Clipping the content first (and not the glass) keeps Tahoe's own rim intact.
            self.clipShape(shape)
                .glassEffect(Self.glass(tint: tint, interactive: interactive, clear: clear), in: shape)
        } else {
            self.background(
                shape.fill(.ultraThinMaterial)
                    .overlay(shape.fill(tint ?? .clear))
                    .overlay(shape.stroke(Color.white.opacity(0.12), lineWidth: 1))
            )
            .clipShape(shape)
        }
    }

    /// Convenience: rounded-rectangle glass.
    public func liquidGlass(cornerRadius: CGFloat, tint: Color? = nil, interactive: Bool = false) -> some View {
        liquidGlass(
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), tint: tint, interactive: interactive)
    }

    /// Convenience: capsule glass, the shape of every Tahoe control.
    public func liquidGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        liquidGlass(in: Capsule(), tint: tint, interactive: interactive)
    }
}

extension View {
    @available(macOS 26.0, *)
    fileprivate static func glass(tint: Color?, interactive: Bool, clear: Bool) -> Glass {
        var glass = clear ? Glass.clear : Glass.regular
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }
}
