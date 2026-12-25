import SwiftUI
import Tintype
import UIKit

final class UIKitGridDemoController: UIViewController {
    private let gridView: TintypeGridView<String>

    init(source: any PhotoSource<String>) {
        self.gridView = TintypeGridView(source: source)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = gridView
    }

    func apply(
        source: any PhotoSource<String>,
        isMultiSelectEnabled: Bool,
        selectedIDs: Set<String>,
        onTap: @escaping (Int, String) -> Void,
        onSelectionChange: @escaping (Set<String>) -> Void
    ) {
        gridView.source = source
        gridView.isMultiSelectEnabled = isMultiSelectEnabled
        gridView.selectedIDs = selectedIDs
        gridView.onTap = onTap
        gridView.onSelectionChange = onSelectionChange
    }
}

struct UIKitGridDemoView: UIViewControllerRepresentable {
    let source: any PhotoSource<String>
    let isMultiSelectEnabled: Bool
    @Binding var selectedIDs: Set<String>
    let onTap: (Int, String) -> Void

    func makeUIViewController(context: Context) -> UIKitGridDemoController {
        let controller = UIKitGridDemoController(source: source)
        configure(controller)
        return controller
    }

    func updateUIViewController(_ uiViewController: UIKitGridDemoController, context: Context) {
        configure(uiViewController)
    }

    private func configure(_ controller: UIKitGridDemoController) {
        let selection = $selectedIDs
        controller.apply(
            source: source,
            isMultiSelectEnabled: isMultiSelectEnabled,
            selectedIDs: selection.wrappedValue,
            onTap: onTap,
            onSelectionChange: { selection.wrappedValue = $0 }
        )
    }
}
