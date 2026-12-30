import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// "Choose Picture", one button that offers Photos and Files, for a picture, a GIF or a video. A picture that is not square asks which part small covers show.
struct ArtworkPickButtons: View {
    var id = "artwork"
    /// Opens the choice by itself.
    var asks: Binding<Bool>? = nil
    let done: (PickedArtwork) -> Void
    @State private var photo: PhotosPickerItem?
    @State private var choosingPhoto = false
    @State private var choosingFile = false
    @State private var working = false
    @State private var cropping: Cropping?
    @State private var message: String?
    private struct Cropping: Identifiable { let id = UUID(); let picked: PickedArtwork }

    var body: some View {
        Group {
            // everything that is presented hangs on this one row: on the group, every row would present it once more
            presenting(Menu {
                Button { choosingPhoto = true } label: { Label("Photos", systemImage: "photo") }.accessibilityIdentifier("\(id).photos")
                Button { choosingFile = true } label: { Label("Files", systemImage: "folder") }.accessibilityIdentifier("\(id).files")
            } label: { Label("Choose Picture", systemImage: "photo").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                .accessibilityIdentifier("\(id).choose"))
            if working { HStack(spacing: 8) { ProgressView(); Text("Preparing…").foregroundStyle(Theme.secondaryText) } }
        }
        .disabled(working)
    }

    private func presenting(_ row: some View) -> some View {
        row.background {
            Color.clear
                .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .any(of: [.images, .videos]))
                .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image, .movie, .gif]) { r in if case .success(let u) = r { read(u) } }
                .sheet(item: $cropping) { c in SquareChooser(picked: c.picked, done: done) }
                .confirmationDialog("Change Artwork", isPresented: asks ?? .constant(false), titleVisibility: .visible) {
                    Button("Choose from Photos") { choosingPhoto = true }
                    Button("Choose from Files") { choosingFile = true }
                }
                .alert("Artwork", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} } message: { Text(message ?? "") }
        }
        .onChange(of: photo) { item in
            guard let item else { return }
            photo = nil; working = true
            Task { @MainActor in
                defer { working = false }
                do {
                    guard let f = try await item.loadTransferable(type: PickedFile.self) else { throw ClipMaker.Problem.unreadable }
                    defer { try? FileManager.default.removeItem(at: f.url) }
                    show(try await ClipMaker.pick(f.url))
                } catch { message = error.localizedDescription }
            }
        }
    }

    private func read(_ u: URL) {
        working = true
        Task { @MainActor in
            defer { working = false }
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            do { show(try await ClipMaker.pick(u)) } catch { message = error.localizedDescription }
        }
    }

    private func show(_ p: PickedArtwork) { if p.isSquare { done(p) } else { cropping = Cropping(picked: p) } }
}

/// A picture or video from Photos, copied as it is.
private struct PickedFile: Transferable {
    let url: URL
    private static func copy(_ r: ReceivedTransferredFile) throws -> PickedFile {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("picked-\(UUID().uuidString).\(r.file.pathExtension)")
        try FileManager.default.copyItem(at: r.file, to: u)
        return PickedFile(url: u)
    }
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .gif, importing: copy)
        FileRepresentation(importedContentType: .movie, importing: copy)
        FileRepresentation(importedContentType: .image, importing: copy)
    }
}

/// The whole picture with a square to drag over it.
struct SquareChooser: View {
    @Environment(\.dismiss) private var dismiss
    @State var picked: PickedArtwork
    let done: (PickedArtwork) -> Void
    @State private var at: CGFloat = 0.5
    @State private var from: CGFloat?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                GeometryReader { g in
                    let k = min(g.size.width / picked.aspect, g.size.height), w = k * picked.aspect, h = k, side = min(w, h), room = max(w, h) - side
                    ZStack(alignment: .topLeading) {
                        if let i = UIImage(data: picked.full) { Image(uiImage: i).resizable().frame(width: w, height: h) }
                        Path { p in
                            p.addRect(CGRect(x: 0, y: 0, width: w, height: h))
                            p.addRect(square(w, h, side))
                        }
                        .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
                        Rectangle().strokeBorder(.white, lineWidth: 2).frame(width: side, height: side).offset(x: square(w, h, side).minX, y: square(w, h, side).minY)
                    }
                    .frame(width: w, height: h)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        let start = from ?? at
                        from = start
                        at = min(max(start + (w > h ? v.translation.width : v.translation.height) / max(room, 1), 0), 1)
                    }.onEnded { _ in from = nil })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement()
                    .accessibilityLabel("The part small covers show")
                    .accessibilityValue("\(Int(at * 100)) percent")
                    .accessibilityAdjustableAction { d in at = min(max(at + (d == .increment ? 0.1 : -0.1), 0), 1) }
                }
                Text("Drag the square to the part small covers show. The page itself shows the whole \(picked.clip == nil ? "picture" : "video").")
                    .font(.footnote).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
            }
            .padding(20)
            .navigationTitle("Small Cover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Use") { picked.choose(at); done(picked); dismiss() }.accessibilityIdentifier("squareChooser.use") }
            }
        }
    }

    private func square(_ w: CGFloat, _ h: CGFloat, _ side: CGFloat) -> CGRect { CGRect(x: (w - side) * at, y: (h - side) * at, width: side, height: side) }
}
