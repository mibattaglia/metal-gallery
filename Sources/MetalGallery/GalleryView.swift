#if canImport(UIKit)
    import Metal
    import MetalKit
    import Photos
    import UIKit

    public final class GalleryView<ID: Hashable & Sendable>: UIView {
        private static var autoScrollEdgeZoneHeight: CGFloat { 56 }
        private static var maxAutoScrollSpeed: CGFloat { 720 }

        public var isMultiSelectEnabled = false {
            didSet {
                guard isMultiSelectEnabled != oldValue else { return }
                if !isMultiSelectEnabled {
                    endDragSelect()
                }
                dragPanGesture.isEnabled = isMultiSelectEnabled
            }
        }

        public var selectedIDs: Set<ID> = [] {
            didSet {
                guard selectedIDs != oldValue else { return }
                metalView?.setNeedsDisplay()
            }
        }

        public var onTap: ((Int, ID) -> Void)?
        public var onSelectionChange: ((Set<ID>) -> Void)?

        let scrollView = UIScrollView()
        private(set) var coordinator: GridTextureCoordinator<ID>?

        private var source: any PhotoSource<ID>
        private let interactionDelegate = GridInteractionDelegate()
        private let dragPanGesture = UIPanGestureRecognizer()
        private var metalView: MTKView?
        private var renderer: GridRenderer?
        private var activeDragSweep: DragSelectionSweep<ID>?
        private var lastDragViewportPoint: CGPoint?
        private var autoScrollDisplayLink: CADisplayLink?

        public init(source: any PhotoSource<ID>, frame: CGRect = .zero) {
            self.source = source
            super.init(frame: frame)
            backgroundColor = .systemBackground

            if let device = MTLCreateSystemDefaultDevice(),
                let gridRenderer = try? GridRenderer(device: device)
            {
                let mtkView = MTKView(frame: bounds, device: device)
                mtkView.isPaused = true
                mtkView.enableSetNeedsDisplay = true
                mtkView.framebufferOnly = true
                mtkView.colorPixelFormat = gridRenderer.colorPixelFormat
                mtkView.autoResizeDrawable = true
                mtkView.delegate = interactionDelegate
                addSubview(mtkView)

                let textureCoordinator = GridTextureCoordinator(source: source, renderer: gridRenderer)
                textureCoordinator.onNeedsDisplay = { [weak mtkView] in mtkView?.setNeedsDisplay() }
                textureCoordinator.onSourceChange = { [weak self] change in
                    self?.handleSourceChange(change)
                }
                self.metalView = mtkView
                self.renderer = gridRenderer
                self.coordinator = textureCoordinator
            }

            scrollView.frame = bounds
            scrollView.backgroundColor = .clear
            scrollView.alwaysBounceVertical = true
            scrollView.delegate = interactionDelegate
            addSubview(scrollView)

            scrollView.addGestureRecognizer(
                UITapGestureRecognizer(target: self, action: #selector(didTap(_:)))
            )
            dragPanGesture.addTarget(self, action: #selector(didPan(_:)))
            dragPanGesture.delegate = interactionDelegate
            dragPanGesture.isEnabled = false
            scrollView.addGestureRecognizer(dragPanGesture)

            interactionDelegate.onScroll = { [weak self] in self?.refreshViewport() }
            interactionDelegate.onDraw = { [weak self] view in self?.draw(in: view) }
            interactionDelegate.canBeginDragSelect = { [weak self] in
                guard let self else { return false }
                return self.isMultiSelectEnabled && self.source.count > 0
            }
            interactionDelegate.onAutoScrollTick = { [weak self, weak interactionDelegate] dt in
                guard let self else {
                    interactionDelegate?.onAutoScrollTick = nil
                    return
                }
                self.stepAutoScroll(dt: dt)
            }

            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.metalView?.setNeedsDisplay()
            }

            let center = NotificationCenter.default
            for name in [
                UIApplication.didReceiveMemoryWarningNotification,
                UIApplication.didEnterBackgroundNotification,
            ] {
                center.addObserver(
                    self,
                    selector: #selector(handleCachePurgeNotification),
                    name: name,
                    object: nil
                )
            }
            center.addObserver(
                self,
                selector: #selector(handleForegroundNotification),
                name: UIApplication.willEnterForegroundNotification,
                object: nil
            )
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override public func layoutSubviews() {
            super.layoutSubviews()
            if metalView?.frame != bounds {
                metalView?.frame = bounds
            }
            if scrollView.frame != bounds {
                scrollView.frame = bounds
            }
            refreshViewport()
        }

        override public func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else {
                stopAutoScroll()
                return
            }
            refreshViewport()
        }

        func handleTap(at viewportPoint: CGPoint) {
            guard let index = currentLayout().itemIndex(at: viewportPoint) else { return }
            let id = source.id(at: index)
            if isMultiSelectEnabled {
                selectedIDs = GridSelection.toggling(id, in: selectedIDs)
                onSelectionChange?(selectedIDs)
            } else {
                onTap?(index, id)
            }
        }

        func handleDragSelect(state: UIGestureRecognizer.State, at viewportPoint: CGPoint) {
            guard isMultiSelectEnabled else {
                endDragSelect()
                return
            }
            switch state {
            case .began:
                guard let anchorIndex = currentLayout().clampedItemIndex(near: viewportPoint) else {
                    endDragSelect()
                    return
                }
                let sweep = DragSelectionSweep(
                    initialSelection: selectedIDs,
                    anchorIndex: anchorIndex,
                    anchorID: source.id(at: anchorIndex)
                )
                activeDragSweep = sweep
                lastDragViewportPoint = viewportPoint
                applyDragSweep(sweep, to: anchorIndex)
                updateAutoScroll(for: viewportPoint)
            case .changed:
                guard
                    let sweep = activeDragSweep,
                    let currentIndex = currentLayout().clampedItemIndex(near: viewportPoint)
                else {
                    stopAutoScroll()
                    return
                }
                lastDragViewportPoint = viewportPoint
                applyDragSweep(sweep, to: currentIndex)
                updateAutoScroll(for: viewportPoint)
            case .ended, .cancelled, .failed:
                endDragSelect()
            default:
                break
            }
        }

        func autoScrollVelocity(at viewportPoint: CGPoint) -> CGFloat {
            let topEdge = scrollView.adjustedContentInset.top + Self.autoScrollEdgeZoneHeight
            let bottomEdge =
                bounds.height - scrollView.adjustedContentInset.bottom - Self.autoScrollEdgeZoneHeight
            guard topEdge < bottomEdge else { return 0 }
            if viewportPoint.y < topEdge {
                let intensity = min(max((topEdge - viewportPoint.y) / Self.autoScrollEdgeZoneHeight, 0), 1)
                return -Self.maxAutoScrollSpeed * intensity * intensity
            }
            if viewportPoint.y > bottomEdge {
                let intensity = min(max((viewportPoint.y - bottomEdge) / Self.autoScrollEdgeZoneHeight, 0), 1)
                return Self.maxAutoScrollSpeed * intensity * intensity
            }
            return 0
        }

        func stepAutoScroll(dt: CFTimeInterval) {
            guard
                isMultiSelectEnabled,
                let sweep = activeDragSweep,
                let dragPoint = lastDragViewportPoint
            else {
                stopAutoScroll()
                return
            }
            let velocity = autoScrollVelocity(at: dragPoint)
            guard velocity != 0 else {
                stopAutoScroll()
                return
            }
            let minOffsetY = -scrollView.adjustedContentInset.top
            let maxOffsetY = max(
                minOffsetY,
                scrollView.contentSize.height - bounds.height + scrollView.adjustedContentInset.bottom
            )
            let nextOffsetY = min(
                max(scrollView.contentOffset.y + velocity * CGFloat(dt), minOffsetY),
                maxOffsetY
            )
            guard nextOffsetY != scrollView.contentOffset.y else { return }
            scrollView.contentOffset.y = nextOffsetY
            if let index = currentLayout().clampedItemIndex(near: dragPoint) {
                applyDragSweep(sweep, to: index)
            }
        }

        private func updateAutoScroll(for viewportPoint: CGPoint) {
            guard activeDragSweep != nil, autoScrollVelocity(at: viewportPoint) != 0 else {
                stopAutoScroll()
                return
            }
            guard autoScrollDisplayLink == nil else { return }
            let displayLink = CADisplayLink(
                target: interactionDelegate,
                selector: #selector(GridInteractionDelegate.handleDisplayLink(_:))
            )
            displayLink.add(to: .main, forMode: .common)
            autoScrollDisplayLink = displayLink
        }

        private func stopAutoScroll() {
            autoScrollDisplayLink?.invalidate()
            autoScrollDisplayLink = nil
        }

        private func endDragSelect() {
            activeDragSweep = nil
            lastDragViewportPoint = nil
            stopAutoScroll()
        }

        private func applyDragSweep(_ sweep: DragSelectionSweep<ID>, to index: Int) {
            let updated = sweep.selection(sweepingTo: index, in: source)
            guard updated != selectedIDs else { return }
            selectedIDs = updated
            onSelectionChange?(updated)
        }

        private func currentLayout() -> GridLayout {
            // UIScrollView shifts contentOffset.y to -adjustedContentInset.top at rest, so topInset stays 0.
            GridLayout(
                itemCount: source.count,
                viewportWidth: bounds.width,
                contentOffsetY: scrollView.contentOffset.y
            )
        }

        private func handleSourceChange(_ change: PhotoSourceChange<ID>) {
            source = change.updatedSource
            endDragSelect()

            if !selectedIDs.isEmpty {
                var updatedSelection = selectedIDs
                if change.requiresFullReload {
                    var validIDs = Set<ID>(minimumCapacity: source.count)
                    for index in 0..<source.count {
                        validIDs.insert(source.id(at: index))
                    }
                    updatedSelection.formIntersection(validIDs)
                } else if !change.removedIDs.isEmpty {
                    updatedSelection.subtract(change.removedIDs)
                }
                if updatedSelection != selectedIDs {
                    selectedIDs = updatedSelection
                    onSelectionChange?(updatedSelection)
                }
            }

            let targetSize = CGSize(width: bounds.width, height: currentLayout().contentHeight)
            if scrollView.contentSize != targetSize {
                scrollView.contentSize = targetSize
            }
            let minOffsetY = -scrollView.adjustedContentInset.top
            let maxOffsetY = max(
                minOffsetY,
                targetSize.height - bounds.height + scrollView.adjustedContentInset.bottom
            )
            let clampedOffsetY = min(max(scrollView.contentOffset.y, minOffsetY), maxOffsetY)
            if scrollView.contentOffset.y != clampedOffsetY {
                scrollView.contentOffset.y = clampedOffsetY
            }
            refreshViewport()
        }

        private func refreshViewport() {
            let targetSize = CGSize(width: bounds.width, height: currentLayout().contentHeight)
            if scrollView.contentSize != targetSize {
                scrollView.contentSize = targetSize
            }
            coordinator?.updateViewport(layout: currentLayout(), viewportHeight: bounds.height)
            metalView?.setNeedsDisplay()
        }

        private func draw(in metalView: MTKView) {
            guard
                let renderer,
                let coordinator,
                let renderPassDescriptor = metalView.currentRenderPassDescriptor,
                let drawable = metalView.currentDrawable
            else {
                return
            }
            let currentSource = source
            let currentSelectedIDs = selectedIDs
            renderer.render(
                layout: currentLayout(),
                viewportSize: bounds.size,
                sliceForItem: { coordinator.slice(forItemAt: $0) },
                isItemSelected: { index in
                    !currentSelectedIDs.isEmpty && index < currentSource.count
                        && currentSelectedIDs.contains(currentSource.id(at: index))
                },
                clearColor: resolvedClearColor(),
                into: renderPassDescriptor,
                drawable: drawable
            )
        }

        private func resolvedClearColor() -> MTLClearColor {
            var red: CGFloat = 0
            var green: CGFloat = 0
            var blue: CGFloat = 0
            var alpha: CGFloat = 1
            let color = (backgroundColor ?? .systemBackground).resolvedColor(with: traitCollection)
            guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
                return MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            }
            return MTLClearColor(
                red: Double(red),
                green: Double(green),
                blue: Double(blue),
                alpha: Double(alpha)
            )
        }

        @objc private func didTap(_ recognizer: UITapGestureRecognizer) {
            if recognizer.state == .ended {
                handleTap(at: recognizer.location(in: self))
            }
        }

        @objc private func didPan(_ recognizer: UIPanGestureRecognizer) {
            handleDragSelect(state: recognizer.state, at: recognizer.location(in: self))
        }

        @objc private func handleCachePurgeNotification() {
            coordinator?.purgeCache()
        }

        @objc private func handleForegroundNotification() {
            refreshViewport()
        }
    }

    extension GalleryView where ID == String {
        public convenience init(frame: CGRect = .zero) {
            self.init(source: .photos(), frame: frame)
        }

        public convenience init(
            _ fetchResult: PHFetchResult<PHAsset>,
            frame: CGRect = .zero
        ) {
            self.init(source: .photos(fetchResult), frame: frame)
        }
    }
#endif
