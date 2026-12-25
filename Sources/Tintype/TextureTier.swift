import CoreGraphics

enum TextureTier: Int, CaseIterable, Comparable, Sendable {
    case micro = 0
    case standard = 1
    case hero = 2

    var pixelSize: Int {
        switch self {
        case .micro: 128
        case .standard: 256
        case .hero: 512
        }
    }

    var sliceCapacity: Int {
        switch self {
        case .micro: 1024
        case .standard: 256
        case .hero: 64
        }
    }

    static func target(forDisplayedPixelSize displayedPixelSize: CGFloat) -> TextureTier {
        if displayedPixelSize <= 144 {
            return .micro
        } else if displayedPixelSize <= 320 {
            return .standard
        } else {
            return .hero
        }
    }

    static func < (lhs: TextureTier, rhs: TextureTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct TextureTierMask: OptionSet, Equatable, Sendable {
    let rawValue: UInt8

    init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    init(_ tier: TextureTier) {
        self.rawValue = 1 << UInt8(tier.rawValue)
    }

    static let micro = TextureTierMask(.micro)
    static let standard = TextureTierMask(.standard)
    static let hero = TextureTierMask(.hero)

    func contains(_ tier: TextureTier) -> Bool {
        contains(TextureTierMask(tier))
    }

    /// Picks `target` if resident, otherwise an already-resident higher tier (free downsample),
    /// otherwise the sharpest resident lower tier (progressive blurry fallback).
    func bestAvailable(for target: TextureTier) -> TextureTier? {
        if contains(target) {
            return target
        }
        for tier in TextureTier.allCases where tier > target && contains(tier) {
            return tier
        }
        for tier in TextureTier.allCases.reversed() where tier < target && contains(tier) {
            return tier
        }
        return nil
    }
}
