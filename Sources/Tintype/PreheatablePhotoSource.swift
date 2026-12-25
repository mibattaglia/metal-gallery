protocol PreheatablePhotoSource: PhotoSource {
    func applyPreheat(_ delta: PreheatWindowTracker.Delta)
}
