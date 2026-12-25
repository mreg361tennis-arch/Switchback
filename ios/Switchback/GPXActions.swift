import SwiftUI
import UIKit
import SwitchbackCore
import UniformTypeIdentifiers

/// GPX types the Files picker offers: .gpx, and XML for files saved without the extension.
let gpxTypes: [UTType] = [UTType(filenameExtension: "gpx") ?? .xml, .xml]

/// Reads a file the Files picker returned (it may sit outside the app's sandbox).
func readPicked(_ r: Result<URL, Error>) -> Data? {
    guard case .success(let u) = r else { return nil }
    let scoped = u.startAccessingSecurityScopedResource()
    defer { if scoped { u.stopAccessingSecurityScopedResource() } }
    return try? Data(contentsOf: u)
}

/// On every trail page, beside the other actions: put a GPX file's route on this card, go back to our route,
/// and rename the card. Labeled, one tap each.
struct GPXActions: View {
    @EnvironmentObject var store: DataStore
    var trail: Trail
    @State private var picking = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var problem: String?
    @State private var done: String?
    @State private var working = false

    private var ownVersion: Bool { store.hasOwnVersion(trail) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { picking = true } label: {
                    Label(working ? "Adding…" : "Use GPX", systemImage: "doc.badge.plus").frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("useGPXButton")
                .disabled(working)
                if ownVersion {
                    Button { store.backToOurRoute(trail); done = "Back to our route." } label: {
                        Label("Our route", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel("Back to our route")
                    .accessibilityIdentifier("backToOurRouteButton")
                }
                Button { newName = trail.name; renaming = true } label: {
                    Label("Rename", systemImage: "pencil").frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("renameTrailButton")
            }
            .buttonStyle(.bordered)
            .lineLimit(1)
            if store.linkedPage(of: trail) != nil {
                // her GPX route opens whenever this hike's AllTrails page is opened in Switchback
                HStack(spacing: 6) {
                    Image(systemName: "link").font(.caption)
                    Text("Opens from this hike's AllTrails page").font(.caption)
                    Spacer()
                    Button("Unlink") { store.unlinkExport(trail); done = "Unlinked. The AllTrails page will be matched again." }
                        .font(.caption.weight(.semibold))
                        .accessibilityIdentifier("unlinkExportButton")
                }
                .foregroundStyle(.secondary)
            }
            if let m = problem ?? done {
                Text(m).font(.caption).foregroundStyle(problem != nil ? Color.red : Color.secondary)
            }
        }
        .copyPicker(isPresented: $picking, types: gpxTypes) { urls in
            guard let u = urls.first, let data = try? Data(contentsOf: u) else { problem = "Switchback couldn't open that file."; return }
            working = true; problem = nil; done = nil
            Task { @MainActor in
                problem = await store.useGPX(data, for: trail)
                if problem == nil { done = "Route from your file is on this card." }
                working = false
            }
        }
        .alert("Rename this trail", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { store.rename(trail, to: newName) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Only on your phone.") }
    }
}

/// Saved: build a full trail card from a GPX file (the same as opening a shared .gpx).
struct ImportGPXButton: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var app: AppState
    @State private var picking = false

    var body: some View {
        Button { picking = true } label: { Label("Import GPX", systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon) }
            .accessibilityIdentifier("importGPXButton")
            .copyPicker(isPresented: $picking, types: gpxTypes, multiple: true) { urls in
                // several ticked files: each its own card
                let files = urls.compactMap { try? Data(contentsOf: $0) }
                guard !files.isEmpty else { app.importNote = "Switchback couldn't open that file."; return }
                Task { @MainActor in for d in files { await GPXOpener.open(d, store: store, app: app) } }
            }
    }
}

/// iPhone's file picker as a copy (forOpeningContentTypes, asCopy): the file comes into the app's own space, so
/// it reaches Switchback even when the app is re-signed with another app ID (where .fileImporter's in-place
/// access can silently fail, as on her Feather install). With `multiple`, she ticks files and taps Open.
struct CopyPicker: UIViewControllerRepresentable {
    let types: [UTType]
    var multiple = false
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let p = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        p.allowsMultipleSelection = multiple
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onPick(urls) }
    }
}

extension View {
    /// Picks files as copies; see CopyPicker.
    func copyPicker(isPresented: Binding<Bool>, types: [UTType], multiple: Bool = false, onPick: @escaping ([URL]) -> Void) -> some View {
        sheet(isPresented: isPresented) {
            CopyPicker(types: types, multiple: multiple) { urls in isPresented.wrappedValue = false; onPick(urls) }
                .ignoresSafeArea()
        }
    }
}
