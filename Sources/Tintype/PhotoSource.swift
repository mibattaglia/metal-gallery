import CoreGraphics

public protocol PhotoSource<ID>: Sendable {
    associatedtype ID: Hashable & Sendable

    var count: Int { get }
    func id(at index: Int) -> ID
    func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage?
}
