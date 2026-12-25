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
    }
#endif
