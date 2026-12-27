import Foundation

/// Finds the App Group that the app and its widgets really share.
///
/// Signing tools such as SideStore rename App Groups (they append the account's team id). The new name is
/// written to the app's Info.plist as `ALTAppGroups`, but not always to the widget extension's, and some tools
/// leave it only in the provisioning profile. An extension that looks in its own Info.plist alone then finds no
/// shared folder, and its widgets have nothing to show. So both sides look in every place, in the same order.
enum AppGroup {
    static let configured = "group.io.github.megaideath.seemless"

    /// Possible identifiers, best first. `own` and `app` are the Info.plists of this bundle and the containing app.
    static func candidates(own: [String: Any]?, app: [String: Any]?, profiles: [Data]) -> [String] {
        var ids: [String] = []
        func add(_ list: [String]) { for i in list where !ids.contains(i) { ids.append(i) } }
        func ours(_ i: String) -> Bool { i.hasPrefix(configured) }
        add((app?["ALTAppGroups"] as? [String] ?? []).filter(ours).sorted())
        add((own?["ALTAppGroups"] as? [String] ?? []).filter(ours).sorted())
        let granted = profiles.flatMap(groups(inProfile:))
        add(granted.filter(ours).sorted())
        add([configured])
        // a profile that only has groups with other names (some certificate services)
        add(granted.sorted())
        return ids
    }

    /// The App Groups a provisioning profile grants. The profile is a signed message with a property list inside.
    static func groups(inProfile data: Data) -> [String] {
        guard let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: Data(data[start.lowerBound..<end.upperBound]), format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }

    /// The app's bundle, also when this code runs in the extension (Seemless.app/PlugIns/SeemlessWidgets.appex).
    private static var appBundleURL: URL {
        let u = Bundle.main.bundleURL
        return u.pathExtension == "appex" ? u.deletingLastPathComponent().deletingLastPathComponent() : u
    }

    /// The group this installation can use, with its folder. Looked up once; nil is not remembered.
    static func resolve() -> (id: String, url: URL)? {
        lock.lock(); defer { lock.unlock() }
        if let f = found { return f }
        let app = appBundleURL, own = Bundle.main.bundleURL
        let appInfo = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")) as? [String: Any]
        var profiles: [Data] = []
        for b in app == own ? [app] : [app, own] {
            if let d = try? Data(contentsOf: b.appendingPathComponent("embedded.mobileprovision")) { profiles.append(d) }
        }
        for id in candidates(own: Bundle.main.infoDictionary, app: appInfo, profiles: profiles) {
            if let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) { found = (id, u); return found }
        }
        return nil
    }
    private static let lock = NSLock()
    private static var found: (id: String, url: URL)?
}
