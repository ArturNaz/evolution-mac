import Foundation

/// HSL (h in degrees, s/l in 0…1) → straight-alpha RGBA.
@inline(__always)
func hsla(_ h: Float, _ s: Float, _ l: Float, _ a: Float = 1) -> SIMD4<Float> {
    let c = (1 - abs(2 * l - 1)) * s
    var hp = h.truncatingRemainder(dividingBy: 360) / 60
    if hp < 0 { hp += 6 }
    let x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1))
    let (r, g, b): (Float, Float, Float)
    switch hp {
    case ..<1: (r, g, b) = (c, x, 0)
    case ..<2: (r, g, b) = (x, c, 0)
    case ..<3: (r, g, b) = (0, c, x)
    case ..<4: (r, g, b) = (0, x, c)
    case ..<5: (r, g, b) = (x, 0, c)
    default: (r, g, b) = (c, 0, x)
    }
    let m = l - c / 2
    return SIMD4(r + m, g + m, b + m, a)
}

@inline(__always)
func rgba(_ r: Float, _ g: Float, _ b: Float, _ a: Float = 1) -> SIMD4<Float> {
    SIMD4(r / 255, g / 255, b / 255, a)
}

@inline(__always)
func withAlpha(_ c: SIMD3<Float>, _ a: Float) -> SIMD4<Float> {
    SIMD4(c.x, c.y, c.z, a)
}
