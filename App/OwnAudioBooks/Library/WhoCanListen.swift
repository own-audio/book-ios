import BookLibrary
import SwiftUI

// Copied from own-audio/music-ios (`Library/WhoCanListen.swift`) and adapted to books: one
// book at a time, its grants per book.

/// Whether the listener is the household's admin on a server, asked once per server and
/// remembered while the app runs. Only an admin can say who in the family hears what, so
/// "Who Can Listen" shows only for one. Only own.audio has a household; Audiobookshelf never
/// shows it.
@MainActor @Observable
final class FamilyAdmin {
    static let shared = FamilyAdmin()

    private var isAdmin: [UUID: Bool] = [:]
    @ObservationIgnored private var asking: Set<UUID> = []

    /// The server's source when the listener is its household's admin. The first call for a
    /// server asks it and returns nil; screens update once the answer is in.
    func source(_ model: AppModel, serverId: UUID) -> OwnAudioSource? {
        guard !model.isOffline, let source = model.source(for: serverId) as? OwnAudioSource,
              source.capabilities.contains(.familySharing) else { return nil }
        guard let known = isAdmin[serverId] else {
            ask(serverId, source)
            return nil
        }
        return known ? source : nil
    }

    private func ask(_ id: UUID, _ source: OwnAudioSource) {
        guard !asking.contains(id) else { return }
        asking.insert(id)
        Task {
            // A failed ask is not remembered, so the next screen asks again.
            if let info = try? await source.household() { isAdmin[id] = info.isAdmin }
            asking.remove(id)
        }
    }
}

/// Which family members may hear a book. Save writes each changed member's exceptions for it —
/// the same rules the web console's member settings show.
///
/// The admin's own book, when not shared yet, is shared first and the rules written in the same
/// step, so "only for one person" never passes through "everyone". Admins are not listed: the
/// server never keeps anything shared from them.
struct WhoCanListenSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let source: OwnAudioSource
    let kind: AccessKind
    /// Shared with the family already, anyone's.
    let sharedIds: [String]
    /// The listener's own, not shared yet.
    let privateIds: [String]
    let share: ([String]) async throws -> Void

    private struct Row: Identifiable {
        let member: HouseholdMember
        let initial: GroupState
        var id: String { member.id }
    }

    @State private var state: LoadState<[Row]> = .loading
    @State private var picked: [String: Bool] = [:]
    @State private var isSaving = false
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            LoadStateView(state: state, retry: { Task { await load() } }) { rows in
                List {
                    Section {
                        Text(title)
                            .font(.headline)
                            .listRowBackground(Color.clear)
                    }
                    if rows.isEmpty {
                        Text("There are no other members to set this for.")
                            .foregroundStyle(.secondary)
                    } else {
                        Section {
                            HStack(spacing: Theme.Spacing.sm) {
                                Button("Everyone") { setAll(rows, true) }
                                Button("Nobody") { setAll(rows, false) }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isSaving)
                            .listRowBackground(Color.clear)
                        }
                        Section {
                            ForEach(rows) { row in
                                Toggle(row.member.name, isOn: binding(row.id))
                                    .disabled(isSaving)
                                    .accessibilityIdentifier("listeners.member")
                            }
                        } footer: {
                            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                Text("Other admins can always listen.")
                                if !privateIds.isEmpty {
                                    Text("Saving shares this book with the family, for the members switched on.")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Who Can Listen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { save() }
                            .disabled(!canSave)
                            .accessibilityIdentifier("listeners.save")
                    }
                }
            }
            .alert("Couldn't Save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(isSaving)
        .task { await load() }
    }

    private var canSave: Bool {
        guard case .loaded(let rows) = state else { return false }
        return !rows.isEmpty && !(sharedIds.isEmpty && privateIds.isEmpty)
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { picked[id] ?? false }, set: { picked[id] = $0 })
    }

    private func setAll(_ rows: [Row], _ on: Bool) {
        for row in rows { picked[row.id] = on }
    }

    private func load() async {
        state = .loading
        do {
            let members = try await source.household().members
                .filter { !$0.isMe && !$0.isAdmin && $0.isActive && !$0.isPending }
            var rows: [Row] = []
            for member in members {
                let access = try await source.memberAccess(memberId: member.id)
                // "All" only when what is shared is open to them and nothing is still private.
                var initial: GroupState = sharedIds.isEmpty ? .none : access.groupState(kind, sharedIds)
                if initial == .all, !privateIds.isEmpty { initial = .some }
                rows.append(Row(member: member, initial: initial))
            }
            picked = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.initial == .all) })
            state = .loaded(rows)
        } catch {
            state = .failed((error as? SourceError)?.userMessage ?? error.localizedDescription)
        }
    }

    private func save() {
        guard case .loaded(let rows) = state else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                if !privateIds.isEmpty { try await share(privateIds) }
                let all = sharedIds + privateIds
                for row in rows {
                    let want = picked[row.id] ?? false
                    // Unchanged, with nothing newly shared to tell them about: leave it.
                    if privateIds.isEmpty, row.initial == (want ? .all : .none) { continue }
                    // Read just before writing: the server replaces the whole list, so an old
                    // copy would undo an exception someone set a moment ago.
                    let fresh = try await source.memberAccess(memberId: row.id)
                    let next = fresh.withGroup(kind, all, allow: want)
                    try await source.replaceGrants(memberId: row.id, kind: kind, allow: next.allow, deny: next.deny)
                }
                Haptics.impact(.light)
                dismiss()
            } catch {
                saveError = (error as? SourceError)?.userMessage ?? error.localizedDescription
            }
        }
    }
}
