import SwiftUI
import PhotosUI
import SeemlessCore

/// The local profile's picture: one small JPEG beside the library (in backups, and synchronized when Sync is on).
final class ProfileStore: ObservableObject {
    static let shared = ProfileStore()
    @Published private(set) var image: UIImage?
    private(set) var url: URL?

    /// Called once the library's folder is known.
    func configure(directory: URL) {
        let u = directory.appendingPathComponent("Profile", isDirectory: true).appendingPathComponent("photo.jpg")
        url = u
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let img = (try? Data(contentsOf: u)).flatMap(UIImage.init(data:))
            DispatchQueue.main.async { self?.image = img }
        }
    }

    /// Scales the picture to 512 px, saves it and shows it. Returns false when it cannot be read.
    @discardableResult func setPhoto(_ data: Data) -> Bool {
        guard let url, let src = UIImage(data: data) else { return false }
        let side: CGFloat = 512, scale = side / max(1, min(src.size.width, src.size.height))
        let size = CGSize(width: src.size.width * scale, height: src.size.height * scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let img = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            src.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        guard let jpg = img.jpegData(compressionQuality: 0.85) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpg.write(to: url, options: .atomic)
            image = img
            return true
        } catch {
            Diagnostics.shared.log.record(.app, "profile picture could not be saved", error: error)
            return false
        }
    }

    /// Takes a picture as it is (from a backup or another iPhone), so its content stays the same everywhere.
    func replace(_ data: Data) {
        guard let url, let img = UIImage(data: data) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: url, options: .atomic)) != nil { image = img }
    }

    func removePhoto() {
        if let url { try? FileManager.default.removeItem(at: url) }
        image = nil
    }
}

/// The round profile picture, or initials when there is none.
struct ProfileAvatar: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject var profile = ProfileStore.shared
    @EnvironmentObject var library: LibraryModel
    let size: CGFloat

    var body: some View {
        ZStack {
            if let img = profile.image {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [Theme.accent.mix(.white, 0.25), Theme.accent.mix(.black, 0.2)], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let initials = Self.initials(library.settings.profileName) {
                    Text(initials).font(.system(size: size * 0.4, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                } else {
                    Image(systemName: "person.fill").font(.system(size: size * 0.45)).foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    static func initials(_ name: String?) -> String? {
        let words = (name ?? "").split(separator: " ").prefix(2)
        let s = words.compactMap(\.first).map { String($0).uppercased() }.joined()
        return s.isEmpty ? nil : s
    }
}

/// Edit Profile: name and picture.
struct ProfileEditor: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject var profile = ProfileStore.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var photo: PhotosPickerItem?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    HStack { Spacer(); ProfileAvatar(size: 96); Spacer() }.listRowBackground(Color.clear)
                    PhotosPicker(selection: $photo, matching: .images) { Label("Choose Picture", systemImage: "photo") }
                    if profile.image != nil {
                        Button("Remove Picture", role: .destructive) { profile.removePhoto() }
                    }
                }
                Section("Name") {
                    TextField("Your name", text: $name).textContentType(.name).accessibilityIdentifier("profile.name")
                }
            }
            .navigationTitle("Edit Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        library.settings.profileName = n.isEmpty ? nil : n
                        dismiss()
                    }
                }
            }
            .onAppear { name = library.settings.profileName ?? "" }
            .onChange(of: photo) { item in
                guard let item else { return }
                Task { @MainActor in
                    if let d = try? await item.loadTransferable(type: Data.self), profile.setPhoto(d) { return }
                    message = "The picture could not be read."
                }
            }
            .alert("Seemless", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} } message: { Text(message ?? "") }
        }
    }
}
