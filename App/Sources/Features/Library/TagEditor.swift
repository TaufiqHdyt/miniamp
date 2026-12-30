import AppKit
import MiniAmpKit
import SwiftUI

/// Get Info: edits the tags of one or more tracks.
///
/// Each field starts with the value the tracks share, or empty with "Mixed" when they differ.
/// Only fields that were changed are written: a mixed field left alone keeps each track's own
/// value, and emptying a field removes that tag.
struct TagEditor: View {
    let app: AppState
    let tracks: [TrackInfo]
    @Environment(\.dismiss) private var dismiss
    @State private var section = Section.details
    @State private var hoveredSection: Section?
    @State private var values: [Field: String] = [:]
    @State private var initial: [Field: String] = [:]
    @State private var mixed: Set<Field> = []
    /// One song's lyrics, as in its tags; nil until read (and for several songs).
    @State private var lyrics: String?
    @State private var initialLyrics: String?
    @State private var sidecar: URL?

    private enum Section: String, CaseIterable {
        case details = "Details"
        case artwork = "Artwork"
        case lyrics = "Lyrics"
        case file = "File"

        var icon: String {
            switch self {
            case .details: "slider.horizontal.3"
            case .artwork: "photo"
            case .lyrics: "text.alignleft"
            case .file: "doc"
            }
        }
    }

    private var singleTrack: TrackInfo? { tracks.count == 1 ? tracks.first : nil }

    enum Field: CaseIterable {
        case title, artist, album, albumArtist, genre, year, trackNumber, discNumber

        var label: String {
            switch self {
            case .title: "Title"
            case .artist: "Artist"
            case .album: "Album"
            case .albumArtist: "Album Artist"
            case .genre: "Genre"
            case .year: "Year"
            case .trackNumber: "Track"
            case .discNumber: "Disc"
            }
        }

        var isNumber: Bool { [.year, .trackNumber, .discNumber].contains(self) }

        func value(_ info: TrackInfo) -> String {
            let t = info.track
            switch self {
            case .title: return t.title
            case .artist: return info.artistName ?? ""
            case .album: return info.albumTitle ?? ""
            // Shown only when it's its own tag; the library otherwise falls back to the artist.
            case .albumArtist: return info.albumArtistName == info.artistName ? "" : info.albumArtistName ?? ""
            case .genre: return t.genre ?? ""
            case .year: return t.year.map(String.init) ?? ""
            case .trackNumber: return t.trackNumber.map(String.init) ?? ""
            case .discNumber: return t.discNumber.map(String.init) ?? ""
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                sectionList
                Divider()
                sectionContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(width: 680, height: 498)
        .background(Theme.Palette.window)
        .onAppear(perform: load)
        .task {
            guard let url = singleTrack?.track.url else { return }
            let text = await LocalLyrics.text(of: .embedded, for: url) ?? ""
            guard !Task.isCancelled else { return }
            sidecar = LocalLyrics.sidecar(for: url)
            initialLyrics = text
            lyrics = text
        }
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.inset) {
            Group {
                if let info = singleTrack {
                    ArtworkView(key: info.track.artworkKey, artwork: app.library?.artwork, size: .small,
                                cornerRadius: Theme.Radius.medium)
                } else {
                    Image(systemName: "music.note.list")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .panelSurface()
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 62, height: 62)
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(singleTrack?.track.title ?? CountFormat.songs(tracks.count))
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(headerSubtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Spacing.s)
            if let info = singleTrack {
                Text(TrackFormat.short(info.track))
                    .font(Theme.Typography.playbackFormat)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(Theme.Spacing.page)
    }

    private var headerSubtitle: String {
        guard let info = singleTrack else { return "Only changed fields apply to the selected songs." }
        let credits = [info.artistName, info.albumTitle].compactMap { $0 }.filter { !$0.isEmpty }
        return credits.isEmpty ? info.track.url.lastPathComponent : credits.joined(separator: " · ")
    }

    private var sectionList: some View {
        let sections = singleTrack == nil ? [Section.details, .file] : Section.allCases
        return VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            ForEach(sections, id: \.self) { item in
                Button {
                    section = item
                } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .font(.callout.weight(section == item ? .semibold : .regular))
                        .padding(.horizontal, Theme.Spacing.s)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .interactiveSurface(hovered: hoveredSection == item, selected: section == item)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { hoveredSection = item }
                    else if hoveredSection == item { hoveredSection = nil }
                }
                .accessibilityAddTraits(section == item ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Spacing.m)
        .frame(width: 132)
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch section {
        case .details: details
        case .artwork: artwork
        case .lyrics: lyricsField
        case .file: files
        }
    }

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    heading("Song")
                    ForEach([Field.title, .artist, .album, .albumArtist, .genre], id: \.self) { field in
                        HStack(spacing: Theme.Spacing.m) {
                            Text(field.label)
                                .foregroundStyle(.secondary)
                                .frame(width: 88, alignment: .trailing)
                                .accessibilityHidden(true)
                            input(field)
                        }
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    heading("Release")
                    HStack(spacing: Theme.Spacing.inset) {
                        ForEach([Field.year, .trackNumber, .discNumber], id: \.self) { field in
                            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                Text(field.label).foregroundStyle(.secondary).accessibilityHidden(true)
                                input(field)
                            }
                            .frame(width: 94)
                        }
                    }
                }
            }
            .font(.callout)
            .padding(Theme.Spacing.page)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let info = singleTrack, let key = info.track.artworkKey, let cache = app.library?.artwork {
            ArtworkView(key: key, artwork: cache, size: .large, cornerRadius: Theme.Radius.large)
                .frame(width: 260, height: 260)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Cover artwork")
                .padding(Theme.Spacing.page)
        } else {
            ContentUnavailableView("No Cover Artwork", systemImage: "photo")
        }
    }

    /// The lyrics in the song's tags: plain, or LRC with times.
    @ViewBuilder
    private var lyricsField: some View {
        if lyrics != nil {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                heading("Embedded Lyrics")
                TextEditor(text: Binding(get: { lyrics ?? "" }, set: { lyrics = $0 }))
                    .lyricsTextEditorStyle()
                Text(sidecar.map { "MiniAmp uses the timed lyrics in \($0.lastPathComponent) first. Edit Lyrics can save changes there." }
                     ?? "Paste plain lyrics or Enhanced LRC. Use Edit Lyrics to preview or adjust the timing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Theme.Spacing.page)
        } else {
            ProgressView("Reading lyrics…")
        }
    }

    private var files: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.inset) {
                heading(singleTrack == nil ? "Selected Files" : "Audio File")
                if let track = singleTrack?.track {
                    LabeledContent("Name", value: track.url.lastPathComponent)
                    LabeledContent("Format", value: TrackFormat.short(track))
                    if track.channels > 0 { LabeledContent("Channels", value: track.channels.formatted()) }
                    LabeledContent("Duration", value: TimeFormat.minutes(track.durationMs / 1000))
                    LabeledContent("Size", value: track.fileSize.formatted(.byteCount(style: .file)))
                    Divider()
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text("Location").foregroundStyle(.secondary)
                        Text(track.path).textSelection(.enabled)
                    }
                } else {
                    LabeledContent("Songs", value: tracks.count.formatted())
                    let size = tracks.reduce(Int64(0)) { $0 + $1.track.fileSize }
                    LabeledContent("Total Size", value: size.formatted(.byteCount(style: .file)))
                }
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting(tracks.map(\.track.url))
                }
            }
            .font(.callout)
            .padding(Theme.Spacing.page)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var footer: some View {
        HStack(spacing: Theme.Spacing.s) {
            if !numbersAreValid {
                Label("Enter a positive whole number for Year, Track, or Disc.", systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(Theme.Palette.warning)
            }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Save") {
                app.saveTags(changes, of: tracks)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(changes.isEmpty || !numbersAreValid)
        }
        .padding(.horizontal, Theme.Spacing.page)
        .padding(.vertical, Theme.Spacing.m)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func input(_ field: Field) -> some View {
        TextField(field.label, text: Binding(get: { values[field] ?? "" }, set: { values[field] = $0 }),
                  prompt: Text(mixed.contains(field) ? "Mixed" : ""))
            .textFieldStyle(.roundedBorder)
            .help(field.isNumber ? "Enter a positive whole number. Clear the field to remove the tag." : "")
    }

    private func load() {
        for field in Field.allCases {
            let all = Set(tracks.map(field.value))
            let shared = all.count == 1 ? all.first! : ""
            if all.count > 1 { mixed.insert(field) }
            values[field] = shared
            initial[field] = shared
        }
    }

    private func text(_ field: Field) -> String? {
        let original = initial[field]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let value = (values[field] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Unchanged, or a mixed field still empty: leave the tag alone.
        guard value != original else { return nil }
        return value
    }

    private func number(_ field: Field) -> Int? {
        guard let text = text(field) else { return nil }
        return text.isEmpty ? 0 : Int(text)
    }

    private var numbersAreValid: Bool {
        [Field.year, .trackNumber, .discNumber].allSatisfy { field in
            guard let text = text(field), !text.isEmpty else { return true }
            return Int(text).map { $0 > 0 } ?? false
        }
    }

    private var changes: TagChanges {
        TagChanges(title: text(.title), artist: text(.artist), album: text(.album), albumArtist: text(.albumArtist),
                   genre: text(.genre), year: number(.year), trackNumber: number(.trackNumber),
                   discNumber: number(.discNumber),
                   lyrics: lyrics == initialLyrics ? nil : lyrics?.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
