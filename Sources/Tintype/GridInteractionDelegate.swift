#if canImport(UIKit)
    import MetalKit
    import UIKit

    @MainActor
    final class GridInteractionDelegate: NSObject, UIScrollViewDelegate, MTKViewDelegate,
        UIGestureRecognizerDelegate
    {
        var onScroll: (() -> Void)?
        var onDraw: ((MTKView) -> Void)?
        var canBeginDragSelect: (() -> Bool)?
        var onAutoScrollTick: ((CFTimeInterval) -> Void)?

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            onScroll?()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            view.setNeedsDisplay()
        }

        func draw(in view: MTKView) {
            onDraw?(view)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard
                canBeginDragSelect?() == true,
                let pan = gestureRecognizer as? UIPanGestureRecognizer
            else {
                return false
            }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }

        @objc func handleDisplayLink(_ displayLink: CADisplayLink) {
            guard let onAutoScrollTick else {
                displayLink.invalidate()
                return
            }
            let dt = min(max(displayLink.targetTimestamp - displayLink.timestamp, 1.0 / 240.0), 1.0 / 15.0)
            onAutoScrollTick(dt)
        }
    }
#endif
