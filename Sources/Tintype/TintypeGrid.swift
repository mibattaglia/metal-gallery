#if canImport(UIKit)
    import SwiftUI
    import UIKit

    public struct TintypeGrid<Source: PhotoSource>: UIViewRepresentable {
        @Environment(\.isTintypeMultiSelectEnabled) private var isMultiSelectEnabled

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

        public func makeUIView(context: Context) -> TintypeGridView<Source.ID> {
            let view = TintypeGridView(source: source)
            configure(view)
            return view
        }

        public func updateUIView(_ uiView: TintypeGridView<Source.ID>, context: Context) {
            uiView.source = source
            configure(uiView)
        }

        private func configure(_ uiView: TintypeGridView<Source.ID>) {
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
#endif
