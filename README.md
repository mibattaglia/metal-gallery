# MetalGallery

`MetalGallery` is a small Swift micro-library offering a Metal-backed replacement for `PhotosPicker` when you want an inline, 120Hz GPU-rendered photo grid directly in SwiftUI or UIKit instead of a system modal. `UIScrollView` still drives native scroll physics, momentum, and bounce, while visible thumbnails render in a single instanced Metal draw call backed by a 256-slice 2D texture array. You get single-tap callbacks, Apple Photos-style horizontal drag-to-select with edge auto-scroll, and live `PHPhotoLibraryChangeObserver` updates out of the box.

## Installation

Requires **iOS 17+** and **Swift 6+**. Add `MetalGallery` via Swift Package Manager in Xcode or `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/mibattaglia/metal-gallery.git", branch: "main")
],
targets: [
    .target(
        name: "YourApp",
        dependencies: [
            .product(name: "MetalGallery", package: "metal-gallery")
        ]
    )
]
```

Include `NSPhotoLibraryUsageDescription` in your app's `Info.plist` when reading from the user's photo library.

## Usage

### SwiftUI

```swift
import MetalGallery
import SwiftUI

struct PickerScreen: View {
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []

    var body: some View {
        Gallery()
            .onPhotoTap { index, assetID in
                print("Tapped \(assetID) at \(index)")
            }
            .photoSelection($selectedIDs)
            .galleryMultiSelect(isSelecting)
    }
}
```

### UIKit

```swift
import MetalGallery

let gallery = GalleryView()
gallery.frame = view.bounds
gallery.autoresizingMask = [.flexibleWidth, .flexibleHeight]
gallery.isMultiSelectEnabled = true
gallery.onTap = { index, assetID in print("Tapped \(assetID) at \(index)") }
gallery.onSelectionChange = { selectedIDs in print("Selected \(selectedIDs.count)") }
view.addSubview(gallery)
```

### Custom Albums & Sources

Need something other than the default photo library?
- **Specific album or query:** pass any `PHFetchResult<PHAsset>` to `Gallery(albumFetchResult)` or `GalleryView(albumFetchResult)`.
- **Files, URLs, or synthetic data:** conform your own type to `PhotoSource` (`count`, `id(at:)`, and `loadThumbnail(at:pixelSize:)`) and pass it to `Gallery(source: customSource)` or `GalleryView(source: customSource)`.

## Demo App & Contributing

- **Try the demo:** open `Example/MetalGalleryDemo.xcodeproj` to explore both the SwiftUI and UIKit tabs, complete with a 10,000-tile synthetic stress grid and a live Photo Library toggle.
- **Metal toolchain:** `MetalGallery` compiles `GridShaders.metal` offline during builds, so make sure Xcode's Metal compiler is installed (`xcodebuild -downloadComponent MetalToolchain`).
- **Formatting & tests:** enable the pre-push `swift-format` hook with `git config core.hooksPath .githooks`, and run `swift test` plus iOS Simulator tests (`xcodebuild test -scheme MetalGallery -destination 'platform=iOS Simulator,name=iPhone 17'`).
- **PRs:** keep new APIs minimal, default access control to `private` or `internal`, and open pull requests against `main`.
