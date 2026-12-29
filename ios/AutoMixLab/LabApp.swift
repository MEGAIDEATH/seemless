import SwiftUI

/// AutoMix Lab: a small app beside Seemless to try the new AutoMix engine on real songs. Seemless itself still uses
/// its present engine. Songs are copied into this app and never leave the iPhone; there is no network code here.
@main struct LabApp: App {
    @StateObject private var lab = Lab()
    var body: some Scene {
        WindowGroup { LabView().environmentObject(lab).preferredColorScheme(.dark).tint(Lab.next) }
    }
}
