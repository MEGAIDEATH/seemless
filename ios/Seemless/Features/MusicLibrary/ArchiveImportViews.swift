import SwiftUI
import SeemlessCore

/// Shows the import page for ZIP files opened from anywhere (attached to the root view).
struct ArchiveImportHost: View {
    @ObservedObject var service: ArchiveImportService
    var body: some View {
        Color.clear.sheet(isPresented: $service.showing) { ArchiveImportView(service: service) }
    }
}

/// A ZIP file being imported: how far it is, then what was added.
struct ArchiveImportView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var service: ArchiveImportService

    var body: some View {
        NavigationStack {
            ThemedList(grouped: true) {
                if let p = service.progress {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(p.file).font(.headline).lineLimit(2)
                            if p.total > 0 { ProgressView(value: Double(p.done), total: Double(p.total)) } else { ProgressView() }
                            Text(p.total > 0 ? "Adding song \(min(p.done + 1, p.total)) of \(p.total)" : "Opening…").font(.subheadline.monospacedDigit())
                            if let s = p.song { Text(s).font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                        }
                        .padding(.vertical, 4)
                        Button("Stop Importing", role: .destructive) { service.stop() }.accessibilityIdentifier("zip.stop")
                    } footer: { Text("You can close this page and listen meanwhile. Songs already added stay in your library.") }
                }
                ForEach(service.finished) { f in result(f) }
            }
            .navigationTitle("Import ZIP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(service.progress == nil ? "Done" : "Hide") { dismiss() }.accessibilityIdentifier("zip.done") } }
        }
    }

    @ViewBuilder private func result(_ f: ArchiveImportService.Finished) -> some View {
        Section {
            switch f.outcome {
            case .success(let o):
                Label((o.stopped ? "Stopped. " : "") + o.text, systemImage: o.added + o.known > 0 ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    .accessibilityIdentifier("zip.result")
                ForEach(Array(o.problems.prefix(100).enumerated()), id: \.offset) { _, p in Text(p).font(.footnote).foregroundStyle(Theme.secondaryText) }
            case .failure(let e):
                Label(e.localizedDescription, systemImage: "exclamationmark.triangle").accessibilityIdentifier("zip.result")
            }
        } header: { Text(f.file) }
    }
}

/// Over the Library while a hidden import goes on; a tap brings its page back.
struct ArchiveImportBadge: View {
    @ObservedObject var service: ArchiveImportService
    var body: some View {
        if let p = service.progress, !service.showing {
            Button { service.showing = true } label: {
                Label(p.total > 0 ? "Importing \(min(p.done + 1, p.total)) of \(p.total)" : "Importing…", systemImage: "square.and.arrow.down")
                    .font(.footnote.monospacedDigit()).padding(.horizontal, 14).frame(minHeight: 44).background(.thinMaterial, in: Capsule())
            }
            .buttonStyle(.plain).padding(.top, 8)
        }
    }
}

struct ReceiveButton: View {
    @Binding var receiving: Bool
    var body: some View {
        Button { receiving = true } label: { Label("Receive from Computer", systemImage: "desktopcomputer") }
            .buttonStyle(.bordered).accessibilityIdentifier("receive.open")
    }
}

/// Receive from Computer: the address and the code for a computer's browser, and what has arrived.
struct ReceiveView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var receiver: ComputerReceiver

    init(importer: ArchiveImportService) { _receiver = StateObject(wrappedValue: ComputerReceiver(importer: importer)) }

    var body: some View {
        NavigationStack {
            ThemedList(grouped: true) {
                Section {
                    if let p = receiver.problem { Label(p, systemImage: "exclamationmark.triangle") }
                    else if let a = receiver.address {
                        step(1, "On your computer, open a browser and go to") {
                            Text(a).font(.title3.weight(.semibold).monospaced()).minimumScaleFactor(0.6).lineLimit(1).textSelection(.enabled).accessibilityIdentifier("receive.address")
                        }
                        step(2, "Type this code") {
                            Text(receiver.locked ? "Locked" : String(receiver.code.prefix(3)) + " " + String(receiver.code.suffix(3)))
                                .font(.largeTitle.weight(.bold).monospacedDigit()).accessibilityIdentifier("receive.code")
                                .accessibilityLabel(receiver.locked ? "Locked" : receiver.code.map(String.init).joined(separator: " "))
                            if receiver.locked { Text("Someone typed a wrong code too often.").font(.footnote).foregroundStyle(Theme.secondaryText) }
                            Button("New Code") { receiver.renewCode() }.font(.footnote).buttonStyle(.borderless)
                        }
                        step(3, "Drop a ZIP with songs on the page") { EmptyView() }
                    } else {
                        Label("Connect this iPhone to Wi-Fi, the same one your computer uses.", systemImage: "wifi.exclamationmark")
                        Button("Try Again") { receiver.start(); receiver.refreshAddress() }
                    }
                } footer: { Text("Works with Windows, Mac and Linux, with nothing to install. The computer has to be on the same Wi-Fi. Keep this page open until everything has arrived.") }
                if receiver.arriving != nil || !receiver.items.isEmpty {
                    Section("Received") {
                        if let a = receiver.arriving {
                            row(a.name, "Arriving, \(Int(a.fraction * 100))%") { ProgressView(value: a.fraction) }
                        }
                        ForEach(receiver.items) { i in
                            row(i.name, text(i.status)) {
                                if i.status.state == .importing, i.status.total > 0 { ProgressView(value: Double(i.status.done), total: Double(i.status.total)) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Receive from Computer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { receiver.start(); UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { receiver.stop(); UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: phase) { p in
            if p == .active { receiver.start(); receiver.refreshAddress() } else if p == .background { receiver.stop() }
        }
    }

    private func step<C: View>(_ n: Int, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)").font(.headline.monospacedDigit()).foregroundStyle(Theme.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 6) { Text(title); content() }
        }
        .padding(.vertical, 4)
    }

    private func row<C: View>(_ name: String, _ text: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).lineLimit(2)
            Text(text).font(.footnote.monospacedDigit()).foregroundStyle(Theme.secondaryText)
            content()
        }
    }

    private func text(_ s: ReceiverConnection.Status) -> String {
        switch s.state {
        case .waiting, .unknown: return "Waiting"
        case .importing: return s.total > 0 ? "Adding song \(min(s.done + 1, s.total)) of \(s.total)" : "Adding"
        case .done, .failed: return s.text
        }
    }
}
