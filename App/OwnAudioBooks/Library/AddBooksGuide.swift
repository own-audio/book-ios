import BookLibrary
import SwiftUI

/// How books get onto an own.audio server: it has none of its own, the listener brings their
/// audiobooks, from this device or from a computer on the web. Nearly everyone who made an
/// account in the apps left with an empty library (2026-12), so an empty Home shows this, lit
/// up, instead of a bare "library is empty". As in own.audio Music.
struct AddBooksGuide: View {
    @Environment(AppModel.self) private var model
    let serverId: UUID

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var glowing = false
    @State private var isImporting = false
    @State private var isNarrating = false

    private var server: ServerRecord? { model.servers.first { $0.id == serverId } }
    private var web: URL? { server.map { ServerSetup.ownAudioWebAddress(for: $0.host) } }
    private var webName: String { web.flatMap { $0.host(percentEncoded: false) } ?? "" }

    private var importTitle: LocalizedStringKey {
        if Platform.isMac { return "Upload from This Mac" }
        return UIDevice.current.userInterfaceIdiom == .pad ? "Upload from This iPad" : "Upload from This iPhone"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Label("Add Your Audiobooks", systemImage: "books.vertical")
                .font(.headline)
                .foregroundStyle(Theme.Colors.accent)
            Text("own.audio has no books of its own: you listen to your own audiobooks. Upload them once and they play on all your devices, where you left off.")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Button { isImporting = true } label: {
                Label(importTitle, systemImage: "square.and.arrow.up")
                    .bold()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Theme.Spacing.xs)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.Colors.accent)
            .shadow(color: Theme.Colors.accent.opacity(glowing ? 0.6 : 0), radius: 12)
            .disabled(!model.canImport(serverId: serverId))
            .accessibilityIdentifier("addBooks.import")
            Text("One book at a time: its audio files or its folder from the Files app. The title and author are filled in from the files.")
                .font(.footnote)
                .foregroundStyle(Theme.Colors.muted)
                .fixedSize(horizontal: false, vertical: true)
            if model.canNarrate(serverId: serverId) {
                Button { isNarrating = true } label: {
                    Label("Narrate an Ebook…", systemImage: "text.book.closed")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("addBooks.narrate")
            }

            if let web {
                Divider()
                Text("Or from a computer")
                    .font(.subheadline.bold())
                Text("Open \(webName) in a browser, sign in with this account, and under Audiobooks choose Add.")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.Spacing.sm) {
                    Link(destination: web.appending(path: "audiobooks/upload")) {
                        Label("Open \(webName)", systemImage: "safari")
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("addBooks.open")
                    ShareLink(item: web.appending(path: "audiobooks/upload")) {
                        Label("Send Link", systemImage: "paperplane")
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("addBooks.share")
                }
                .buttonStyle(.bordered)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
        }
        .padding(Theme.Spacing.lg)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.miniPlayer)
                .fill(Theme.Colors.accent.opacity(0.08))
                .strokeBorder(Theme.Colors.accent.opacity(0.5), lineWidth: 1.5)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { glowing = true }
        }
        .sheet(isPresented: $isImporting) { ImportBookView(serverId: serverId) }
        .sheet(isPresented: $isNarrating) { NarrateBookView(serverId: serverId) }
        .accessibilityElement(children: .contain)
        // On an iPad the card keeps a readable width, in the middle.
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
    }
}
