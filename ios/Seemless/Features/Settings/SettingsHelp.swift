import SwiftUI
import SeemlessCore

/// Settings stay short: names and controls only. What a setting does in detail, and what is sent where,
/// is one tap away behind the info button of each settings page.
struct SettingsTopic: Identifiable, Hashable {
    let title: String
    let text: String
    var id: String { title }
}

enum SettingsHelp {
    static let smartLoop = SettingsTopic(title: "Smart Loop", text: "With loop features off, songs play normally, no loop detection runs and loop controls are hidden. Saved loops are kept and come back when you turn them on.\n\nCrossfade at the seam: Automatic uses the crossfade measured for each loop, short when the waveforms line up at the seam and longer when they do not. 0 ms is a sample-exact cut.")
    static let playback = SettingsTopic(title: "Playback", text: "Gapless: the next song starts at the exact last sample of the current one. A song with its seamless loop on keeps looping until you move on.")
    static let sound = SettingsTopic(title: "Sound", text: "Normalisation measures each song once (EBU R128) and plays it at one fixed gain, never higher than its true peak allows. There is no limiter or compressor, so nothing clips and the dynamics stay as mastered. Files are never changed.")
    static let services = SettingsTopic(title: "Services and privacy", text: "Nothing is sent anywhere unless you turn it on. Lyrics and artwork lookups send only title, artist, album and length; scrobbling sends what you listened to.\n\nOnline Information looks up artists and recognised songs on MusicBrainz, the Apple iTunes catalogue and Wikidata/Wikipedia: only artist names, song titles and ISRCs are sent, never audio or your history. The Metadata Fetcher sends only the search words you see, with your own Apify token.\n\nOnline Discovery (New) sends the names of the artists you listen to and follow to Apple’s iTunes catalogue to find their releases and songs; the ranking is worked out on this iPhone. For Similar Artists and Rotation, artist names also go to MusicBrainz and ListenBrainz. Song previews are streamed from Apple and not kept; to measure the tempo of a song you don’t have, its preview is loaded over Wi-Fi and deleted at once. Auto Fix Tags sends song, artist and album names to the same catalogue; Animated Artwork opens the public Apple Music pages of your albums and artists.")
    static let history = SettingsTopic(title: "History", text: "History powers Recap, Replay, Rotation, statistics and milestones. It stays on this iPhone.")
    static let library = SettingsTopic(title: "Library", text: "Loop exports use the same format as Seemless for Android and desktop (no audio, no file paths). Duplicates are only listed; nothing is deleted automatically.")
    static let mixes = SettingsTopic(title: "Personalised Mixes", text: "Mixes are made on this iPhone from your library and listening history: moods, seasons, favourites and new music. They change a little every day. A mix you do not open on three days on which you use Seemless makes room for another and comes back two weeks later. A mix you add to your playlists stays there and keeps updating; songs you add to it stay, songs you remove stay away.\n\nThere is a Rotation for the music you listen to now, others for different genres in your library, and a fast and a slow one. They also hold songs you do not have; for these, artist names are looked up online when Online Information is on.")
    static let widgets = SettingsTopic(title: "Widgets", text: "Add Seemless widgets from the Home Screen or Lock Screen. Widgets show what Seemless last saved; iOS decides how often they update, so they can lag behind. The Live Activity shows the playing song on the Lock Screen and in the Dynamic Island.\n\nWidget data “Not available” means this installation has no shared App Group (for example when the signing service removed it), so widgets cannot show your data.")
    static let formats = SettingsTopic(title: "Formats", text: "FLAC, WAV, AIFF, CAF, ALAC, AAC/M4A and MP3 are decoded by iOS. Ogg Vorbis is decoded by stb_vorbis (MIT / public domain). Ogg Opus, WMA, APE and DRM-protected Apple Music songs cannot be played.")
    static let main = [smartLoop, playback, sound, services, history, library, mixes, widgets, formats]

    static let autoMix = SettingsTopic(title: "AutoMix", text: "AutoMix joins one song to the next like a DJ, and a repeated song to its own beginning. Automatic listens to both songs and picks the way that suits them: their beats and phrases line up while drums, bass and lead change hands one after the other; without a common beat they melt into each other; when the tempos are far apart the ending song echoes away on the beat. Songs that do not go together at all, and the next track of the same album, simply follow. The mix is prepared while the song plays, so right after a skip near the end of a song the next one may just follow. AutoMix never changes a song's own seamless loop, and everything is worked out on this iPhone.")
    static let shuffle = SettingsTopic(title: "Smart shuffle", text: "Smart shuffle is still random: every song can come up; skips and recent plays only make a song tend to appear later.")
    static let lastFm = SettingsTopic(title: "Last.fm", text: "Seemless has no built-in Last.fm key. Create a free API account at last.fm/api/account/create and enter its key and secret; they are stored in the iOS Keychain on this device only.")
    static let listenBrainz = SettingsTopic(title: "ListenBrainz", text: "Your token is at listenbrainz.org/settings. It is kept in the Keychain.")
    static let scrobbleRules = SettingsTopic(title: "What counts as a listen", text: "A song counts when it is longer than 30 s and was heard for half its length or 4 minutes. Each seamless loop pass counts once. Listens are kept and retried when offline; none is sent twice.")
    static let equalizer = SettingsTopic(title: "Equalizer", text: "Clipping protection lowers the level by the largest boost, so boosting a band cannot distort.")
    static let accent = SettingsTopic(title: "Accent", text: "Seemless: the theme's own accent.\nCustom: colours too dark or too light for the theme are adjusted to stay readable (at least 3:1 contrast).\nNow Playing: taken from the artwork of the song that is playing and adjusted for contrast; without artwork the theme's accent is used.\nAlbum: album pages take their colour from the album's artwork; everywhere else uses the theme's accent.")
    static let nowPlayingLook = SettingsTopic(title: "Now Playing", text: "Animated GIF and WebP artwork plays when an animation mode is on. Moving backgrounds, the starfield and artwork pause when Now Playing is closed and stay still with Reduce Motion or Low Power Mode on.")
    static let sync = SettingsTopic(title: "Sync", text: "Each iPhone writes its own files into the folder you chose and reads those of the others. Your iCloud Drive carries them; Seemless has no server and sees nothing. Choose the same folder on both iPhones, signed in to the same Apple Account.\n\nWhen something was changed on both iPhones before they synced, playlists keep the songs added on either one; for anything else the later change is kept and listed here. Deleting a song never deletes its music on another iPhone.\n\nPictures of songs are not sent. The folder holds a list of your songs as a JSON file you can read, and each iPhone gets missing pictures from Apple’s catalogue by artist and album. Your profile picture and pictures you chose for playlists are still sent, because they exist nowhere else.\n\nMusic files, Last.fm and ListenBrainz sign-ins, the Apify token, music folders and online permissions stay on each iPhone.\n\nSeemless is installed with SideStore, which cannot give an app its own iCloud storage. That is why it uses a folder.")
    static let backup = SettingsTopic(title: "Backups", text: "A backup is a single ZIP in Files › On My iPhone › Seemless › Backups with every song's information and edits, saved loops, playlists, smart playlists, listening history, Replays, milestones, favourites, artwork, your name and picture, and all settings. Last.fm and ListenBrainz sign-ins and the Apify token are never included, and music-folder access does not carry over.\n\nA backup is checked completely before anything changes. Merging keeps everything here and adds what the backup has; songs already here are kept once, with favourites, ratings and play counts combined. Replacing makes this library exactly the backup's.")
    static let folders = SettingsTopic(title: "Music folders", text: "Seemless reads these folders and their subfolders. Songs are played where they are unless you choose to copy them in. Removing a folder removes its songs from Seemless only; nothing in the folder is deleted.\n\nCopying uses space on this iPhone but keeps songs playable if the folder becomes unavailable (for example an external drive or an iCloud folder that is not downloaded).")
    static let filesExport = SettingsTopic(title: "Export to Files", text: "Your songs are in Files › On My iPhone › Seemless › Music, by artist and album. Deleting a file there takes the music away from its song. Beside it are Backups, Exports, Playlists, SavedLoops, Artwork, Lyrics and Metadata. These exports are for other apps; use Backup & Restore to move Seemless itself.")
}

/// The secondary information view of a settings page.
struct SettingsHelpView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @Environment(\.dismiss) private var dismiss
    let topics: [SettingsTopic]

    var body: some View {
        NavigationStack {
            ThemedList(grouped: true) {
                ForEach(topics) { t in
                    Section(t.title) { Text(t.text).font(.subheadline).fixedSize(horizontal: false, vertical: true) }
                }
            }
            .navigationTitle("About These Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

private struct SettingsHelpButton: ViewModifier {
    let topics: [SettingsTopic]
    @State private var showing = false
    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showing = true } label: { Image(systemName: "info.circle") }
                        .accessibilityLabel("About These Settings")
                        .accessibilityIdentifier("settings.help")
                }
            }
            .sheet(isPresented: $showing) { SettingsHelpView(topics: topics) }
    }
}

extension View {
    /// Adds the info button that opens the explanations of this settings page.
    func settingsHelp(_ topics: [SettingsTopic]) -> some View { modifier(SettingsHelpButton(topics: topics)) }
}
