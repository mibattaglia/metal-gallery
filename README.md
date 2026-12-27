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

## Creating Photo Sources

### PhotoKit Albums & Filtered Queries

`Gallery()` and `GalleryView()` default to all photos sorted newest-first. For a specific album or filtered query, pass any `PHFetchResult<PHAsset>` directly—or use `.photos(_:imageManager:)` to share a `PHCachingImageManager` with a detail viewer:

```swift
import MetalGallery
import Photos

let options = PHFetchOptions()
options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

if let album = PHAssetCollection.fetchAssetCollections(
    with: .smartAlbum, subtype: .smartAlbumFavorites, options: nil
).firstObject {
    let favorites = PHAsset.fetchAssets(in: album, options: options)
    let swiftUIGallery = Gallery(favorites)
    let uiKitGallery = GalleryView(favorites)

    let sharedManager = PHCachingImageManager()
    let sharedGallery = Gallery(source: .photos(favorites, imageManager: sharedManager))
}
```

### Custom `PhotoSource` (Files, URLs, or Synthetic Data)

Conform any `Sendable` type to `PhotoSource` by implementing `count`, `id(at:)`, and `loadThumbnail(at:pixelSize:)`:

```swift
import Foundation
import ImageIO
import MetalGallery

struct DiskPhotoSource: PhotoSource {
    let fileURLs: [URL]
    var count: Int { fileURLs.count }
    func id(at index: Int) -> URL { fileURLs[index] }

    func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? {
        guard fileURLs.indices.contains(index), pixelSize > 0,
            let source = CGImageSourceCreateWithURL(fileURLs[index] as CFURL, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

let gallery = Gallery(source: DiskPhotoSource(fileURLs: urls))
```

## Demo App & Contributing

- **Try the demo:** open `Example/MetalGalleryDemo.xcodeproj` to explore both the SwiftUI and UIKit tabs, complete with a 10,000-tile synthetic stress grid and a live Photo Library toggle.
- **Metal toolchain:** `MetalGallery` compiles `GridShaders.metal` offline during builds, so make sure Xcode's Metal compiler is installed (`xcodebuild -downloadComponent MetalToolchain`).
- **Formatting & tests:** enable the pre-push `swift-format` hook with `git config core.hooksPath .githooks`, and run `swift test` plus iOS Simulator tests (`xcodebuild test -scheme MetalGallery -destination 'platform=iOS Simulator,name=iPhone 17'`).
- **PRs:** keep new APIs minimal, default access control to `private` or `internal`, and open pull requests against `main`.
