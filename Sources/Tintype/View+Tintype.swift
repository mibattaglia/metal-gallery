#if canImport(UIKit)
    import SwiftUI

    extension EnvironmentValues {
        @Entry var isTintypeMultiSelectEnabled = false
    }

    extension View {
        public func tintypeMultiSelect(_ isEnabled: Bool = true) -> some View {
            environment(\.isTintypeMultiSelectEnabled, isEnabled)
        }
    }
#endif
