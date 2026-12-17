import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Collapsible bottom playlist drawer underneath the transport controls.
/// Supports multiple playlists, search filter, folder/file drag-and-drop, drag-to-reorder, and double-click playback.
struct PlaylistPaneView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var selectedTrackIDs = Set<UUID>()
    @State private var isDropTargeted = false
    @State private var showNewPlaylistPopover = false
    @State private var newPlaylistName = ""
    @State private var showRenamePopover = false
    @State private var renamePlaylistName = ""

    var body: some View {
        VStack(spacing: 0) {
            // Playlist Header Bar
            HStack(spacing: 8) {
                Text("Playlists:")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)

                Picker("", selection: Binding(
                    get: { coordinator.playlistStore.selectedPlaylistID },
                    set: { coordinator.playlistStore.selectedPlaylistID = $0 }
                )) {
                    ForEach(coordinator.playlistStore.playlists) { pl in
                        Text("\(pl.name) (\(pl.tracks.count))").tag(pl.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 190)

                Button {
                    newPlaylistName = ""
                    showNewPlaylistPopover = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("New Playlist")
                .popover(isPresented: $showNewPlaylistPopover) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("New Playlist")
                            .font(.headline)
                        TextField("Playlist name", text: $newPlaylistName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 200)
                            .onSubmit(createPlaylist)
                        HStack {
                            Spacer()
                            Button("Cancel") { showNewPlaylistPopover = false }
                            Button("Create", action: createPlaylist)
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(12)
                }

                Button {
                    renamePlaylistName = coordinator.playlistStore.selectedPlaylist.name
                    showRenamePopover = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Rename Playlist")
                .popover(isPresented: $showRenamePopover) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Rename Playlist")
                            .font(.headline)
                        TextField("Playlist name", text: $renamePlaylistName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 200)
                            .onSubmit(renamePlaylist)
                        HStack {
                            Spacer()
                            Button("Cancel") { showRenamePopover = false }
                            Button("Save", action: renamePlaylist)
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(12)
                }

                Button {
                    coordinator.playlistStore.deleteSelectedPlaylist()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Remove Current Playlist")

                Button {
                    openMIDIFileDialog()
                } label: {
                    Label("Add MIDI", systemImage: "folder.badge.plus")
                        .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                // Search Filter
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Filter tracks...", text: Binding(
                        get: { coordinator.playlistStore.searchQuery },
                        set: { coordinator.playlistStore.searchQuery = $0 }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .frame(width: 150)

                    if !coordinator.playlistStore.searchQuery.isEmpty {
                        Button {
                            coordinator.playlistStore.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        coordinator.isPlaylistExpanded = false
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Collapse Playlist (⌘L)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(nsColor: NSColor(calibratedWhite: 0.065, alpha: 1.0)))

            Divider().opacity(0.3)

            // Track List or Drop Prompt
            if coordinator.playlistStore.filteredTracks.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(coordinator.playlistStore.searchQuery.isEmpty
                         ? "Drop .mid files or folders here"
                         : "No tracks match '\(coordinator.playlistStore.searchQuery)'")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: NSColor(calibratedWhite: 0.05, alpha: 1.0)))
            } else {
                List(selection: $selectedTrackIDs) {
                    ForEach(coordinator.playlistStore.filteredTracks) { track in
                        trackRow(track)
                            .tag(track.id)
                            .contentShape(Rectangle())
                            .draggable(track.id.uuidString)
                            .dropDestination(for: String.self) { items, _ in
                                guard coordinator.playlistStore.searchQuery.isEmpty,
                                      let first = items.first,
                                      let draggedID = UUID(uuidString: first) else {
                                    return false
                                }
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    coordinator.playlistStore.moveTrack(id: draggedID, toTargetID: track.id)
                                }
                                return true
                            }
                            .onTapGesture(count: 2) {
                                coordinator.playTrack(track)
                            }
                            .contextMenu {
                                Button("Play") {
                                    coordinator.playTrack(track)
                                }
                                Button("Remove from Playlist", role: .destructive) {
                                    coordinator.playlistStore.removeTracks(ids: [track.id])
                                }
                            }
                    }
                    .onMove { indices, newOffset in
                        if coordinator.playlistStore.searchQuery.isEmpty {
                            coordinator.playlistStore.moveTracks(from: indices, to: newOffset)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color(nsColor: NSColor(calibratedWhite: 0.05, alpha: 1.0)))
                .onDeleteCommand {
                    if !selectedTrackIDs.isEmpty {
                        coordinator.playlistStore.removeTracks(ids: selectedTrackIDs)
                        selectedTrackIDs.removeAll()
                    }
                }
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .background(Color.accentColor.opacity(0.08))
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
            return true
        }
    }

    private func trackRow(_ track: PlaylistTrack) -> some View {
        let isCurrent = coordinator.currentTrack?.id == track.id
        return HStack(spacing: 8) {
            if coordinator.playlistStore.searchQuery.isEmpty {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .help("Drag to reorder")
            }

            Image(systemName: isCurrent ? (coordinator.isPlaying ? "speaker.wave.2.fill" : "pause.fill") : "music.note")
                .font(.system(size: 10.5))
                .foregroundStyle(isCurrent ? Color.accentColor : .secondary.opacity(0.6))
                .frame(width: 14)

            Text(track.title)
                .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                .lineLimit(1)

            Spacer()

            Text("\(track.formattedDuration) · \(track.formattedBPM)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func createPlaylist() {
        coordinator.playlistStore.createPlaylist(name: newPlaylistName)
        showNewPlaylistPopover = false
    }

    private func renamePlaylist() {
        coordinator.playlistStore.renameSelectedPlaylist(to: renamePlaylistName)
        showRenamePopover = false
    }

    private func openMIDIFileDialog() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType.midi]
        panel.prompt = "Add to Playlist"
        if panel.runModal() == .OK {
            coordinator.handleDroppedURLs(panel.urls, autoPlayFirstMIDI: false)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        var urls: [URL] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty {
                coordinator.handleDroppedURLs(urls, autoPlayFirstMIDI: false)
            }
        }
    }
}
