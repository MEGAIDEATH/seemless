import SwiftUI
import SeemlessCore

/// An artist who may not be in the library: what is known to find them online.
struct OnlineArtist: Hashable {
    var name: String
    var catalogueId: Int?
    var musicBrainzId: String?
    var key: String { PrimaryArtist.key(name) }
}

/// A page that can be opened from anywhere (Now Playing, menus, New) on the tab the user is on.
enum PageRoute: Hashable {
    case artist(ArtistID), album(AlbumID)
    /// An artist or a release from the catalogue, whether or not anything of it is in the library.
    case onlineArtist(OnlineArtist), release(CatalogueItem)
}

/// A page to open, and the tab to open it on.
struct PageRequest: Equatable { let tab: String, page: PageRoute }

struct PageView: View {
    let route: PageRoute
    var body: some View {
        switch route {
        case .artist(let id): ArtistDetailView(artistId: id)
        case .album(let id): AlbumDetailView(albumId: id)
        case .onlineArtist(let a): ArtistDetailView(artistId: ArtistID(a.key), online: a)
        case .release(let i): ReleaseView(release: i)
        }
    }
}

private struct PageDestinations: ViewModifier {
    @EnvironmentObject var library: LibraryModel
    let tab: String
    @State private var page: PageRoute?

    func body(content: Content) -> some View {
        content
            .navigationDestination(for: PageRoute.self) { PageView(route: $0) }
            .navigationDestination(isPresented: Binding(get: { page != nil }, set: { if !$0 { page = nil } })) {
                if let page { PageView(route: page).id(page) }
            }
            .onAppear { open(library.pageToOpen) }
            .onChange(of: library.pageToOpen) { open($0) }
    }

    private func open(_ request: PageRequest?) {
        guard let request, request.tab == tab else { return }
        library.pageToOpen = nil
        guard page != nil else { page = request.page; return }
        // another page opened this way is already there: leave it first, so the new one is on top
        page = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { page = request.page }
    }
}

extension View {
    /// Lets a tab's navigation stack show every `PageRoute`, and open one when asked to from outside.
    ///
    /// The stacks of these tabs are deliberately not bound to a path: most links here build their page
    /// themselves, and in a stack that is bound to a path the Back button then stops working.
    func pageDestinations(tab: String) -> some View { modifier(PageDestinations(tab: tab)) }
}
