protocol ObservingPhotoSource<ID>: PhotoSource {
    func makeChangeStream() -> AsyncStream<PhotoSourceChange<ID>>
}
