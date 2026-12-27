import MetalGallery
import SwiftUI

@main
struct MetalGalleryDemoApp: App {
    var body: some Scene {
        WindowGroup {
            MetalGalleryDemoRootView()
        }
    }
}

private struct MetalGalleryDemoRootView: View {
    private enum SourceMode: String, CaseIterable {
        case synthetic = "10k Synthetic"
        case library = "Photo Library"
    }

    private let syntheticSource = SyntheticPhotoSource()
    @State private var sourceMode: SourceMode = .synthetic
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var statusMessage = "10,000 synthetic tiles"

    var body: some View {
        TabView {
            demoChrome(title: "SwiftUI Grid") {
                swiftUIGrid
            }
            .tabItem {
                Label("SwiftUI", systemImage: "square.grid.3x3.fill")
            }

            demoChrome(title: "UIKit Grid") {
                UIKitGridDemoView(
                    source: sourceMode == .library ? nil : syntheticSource,
                    isMultiSelectEnabled: isSelecting,
                    selectedIDs: $selectedIDs,
                    onTap: recordTap
                )
                .id(sourceMode)
            }
            .tabItem {
                Label("UIKit", systemImage: "uiwindow.split.2x1")
            }
        }
        .onChange(of: sourceMode) { _, newMode in
            selectedIDs.removeAll()
            switch newMode {
            case .synthetic:
                statusMessage = "10,000 synthetic tiles"
            case .library:
                statusMessage = "Photo Library"
            }
        }
    }

    @ViewBuilder
    private var swiftUIGrid: some View {
        switch sourceMode {
        case .library:
            Gallery()
                .photoSelection($selectedIDs)
                .onPhotoTap(recordTap)
        case .synthetic:
            Gallery(source: syntheticSource)
                .photoSelection($selectedIDs)
                .onPhotoTap(recordTap)
        }
    }

    private func demoChrome<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        NavigationStack {
            content()
                .galleryMultiSelect(isSelecting)
                .safeAreaInset(edge: .bottom) { statusBanner }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Picker("Source", selection: $sourceMode) {
                            ForEach(SourceMode.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if !selectedIDs.isEmpty {
                            Button("Clear") { selectedIDs.removeAll() }
                        }
                        Button(isSelecting ? "Done" : "Select") {
                            isSelecting.toggle()
                        }
                    }
                }
        }
    }

    private var statusBanner: some View {
        HStack {
            Text(bannerText)
                .font(.footnote.monospacedDigit())
                .lineLimit(1)
            Spacer()
            if !selectedIDs.isEmpty {
                Button("Clear") { selectedIDs.removeAll() }
                    .font(.footnote.weight(.semibold))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    private var bannerText: String {
        if isSelecting || !selectedIDs.isEmpty {
            return "\(selectedIDs.count) selected"
        }
        return statusMessage
    }

    private func recordTap(index: Int, id: String) {
        statusMessage = "Tapped #\(index) (\(id))"
    }
}
