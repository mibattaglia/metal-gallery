#if canImport(UIKit)
    import Photos
    import SwiftUI
    import UIKit

    public struct Gallery<Source: PhotoSource>: UIViewRepresentable {
        @Environment(\.isGalleryMultiSelectEnabled) private var isMultiSelectEnabled

        private let source: Source
        private var tapAction: ((Int, Source.ID) -> Void)?
        private var selection: Binding<Set<Source.ID>>?

        public init(source: Source) {
            self.source = source
        }

        public func onPhotoTap(_ action: @escaping (Int, Source.ID) -> Void) -> Self {
            var copy = self
            copy.tapAction = action
            return copy
        }

        public func photoSelection(_ selection: Binding<Set<Source.ID>>) -> Self {
            var copy = self
            copy.selection = selection
            return copy
        }

        public func makeUIView(context: Context) -> GalleryView<Source.ID> {
            let view = GalleryView(source: source)
            configure(view)
            return view
        }

        public func updateUIView(_ uiView: GalleryView<Source.ID>, context: Context) {
            configure(uiView)
        }

        private func configure(_ uiView: GalleryView<Source.ID>) {
            uiView.isMultiSelectEnabled = isMultiSelectEnabled
            uiView.onTap = tapAction
            if let selection {
                uiView.selectedIDs = selection.wrappedValue
                uiView.onSelectionChange = { updated in
                    selection.wrappedValue = updated
                }
            } else {
                uiView.onSelectionChange = nil
            }
        }
    }

    extension Gallery where Source == PhotosPhotoSource {
        public init() {
            self.init(source: .photos())
        }

        public init(_ fetchResult: PHFetchResult<PHAsset>) {
            self.init(source: .photos(fetchResult))
        }
    }
#endif
