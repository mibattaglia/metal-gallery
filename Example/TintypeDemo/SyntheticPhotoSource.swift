import CoreGraphics
import Tintype

struct SyntheticPhotoSource: PhotoSource, Equatable {
    private static let palette: [(background: (CGFloat, CGFloat, CGFloat), accent: (CGFloat, CGFloat, CGFloat))] = [
        ((0.11, 0.19, 0.31), (0.93, 0.62, 0.27)),
        ((0.15, 0.31, 0.27), (0.87, 0.91, 0.78)),
        ((0.36, 0.16, 0.24), (0.95, 0.74, 0.66)),
        ((0.18, 0.22, 0.26), (0.43, 0.77, 0.89)),
        ((0.42, 0.27, 0.14), (0.97, 0.88, 0.64)),
        ((0.23, 0.18, 0.38), (0.76, 0.68, 0.96)),
    ]

    private static let tiles: [CGImage] = {
        let side = 96
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var images: [CGImage] = []
        for (pairIndex, pair) in palette.enumerated() {
            for motif in 0..<3 {
                guard
                    let context = CGContext(
                        data: nil,
                        width: side,
                        height: side,
                        bitsPerComponent: 8,
                        bytesPerRow: 0,
                        space: colorSpace,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    )
                else { continue }

                context.setFillColor(
                    red: pair.background.0,
                    green: pair.background.1,
                    blue: pair.background.2,
                    alpha: 1
                )
                context.fill(bounds)
                context.setFillColor(
                    red: pair.accent.0,
                    green: pair.accent.1,
                    blue: pair.accent.2,
                    alpha: 1
                )

                let s = CGFloat(side)
                switch motif {
                case 0:
                    context.move(to: .zero)
                    context.addLine(to: CGPoint(x: s, y: 0))
                    context.addLine(to: CGPoint(x: 0, y: s))
                    context.closePath()
                    context.fillPath()
                case 1:
                    context.fillEllipse(in: bounds.insetBy(dx: s * 0.22, dy: s * 0.22))
                default:
                    let inset = s * (pairIndex.isMultiple(of: 2) ? 0.2 : 0.26)
                    context.fill(bounds.insetBy(dx: inset, dy: inset))
                }

                if let image = context.makeImage() {
                    images.append(image)
                }
            }
        }
        return images
    }()

    let count: Int

    init(count: Int = 10_000) {
        self.count = count
    }

    func id(at index: Int) -> String {
        "synthetic-\(index)"
    }

    func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? {
        guard index >= 0, index < count, !Self.tiles.isEmpty else { return nil }
        let slot = (index + (index / 4) * 5) % Self.tiles.count
        return Self.tiles[slot]
    }
}
