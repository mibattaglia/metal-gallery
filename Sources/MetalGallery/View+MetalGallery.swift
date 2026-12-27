#if canImport(UIKit)
    import SwiftUI

    extension EnvironmentValues {
        @Entry var isGalleryMultiSelectEnabled = false
    }

    extension View {
        public func galleryMultiSelect(_ isEnabled: Bool = true) -> some View {
            environment(\.isGalleryMultiSelectEnabled, isEnabled)
        }
    }
#endif
