import Foundation

/// A small, seedable random source, so the same seed makes the same result (and tests can check
/// it) while variants still differ from one another.
struct SplitMix: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// In 0..<1.
    mutating func nextUnit() -> Double { Double(next() >> 11) / Double(1 << 53) }

    /// In -1..<1.
    mutating func nextSigned() -> Double { nextUnit() * 2 - 1 }
}
