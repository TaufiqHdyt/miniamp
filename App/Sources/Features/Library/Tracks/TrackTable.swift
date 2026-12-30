import AppKit
import MiniAmpKit
import SwiftUI

/// A table of tracks, backed by NSTableView.
///
/// SwiftUI's Table visits every row on each update: about 200 ms of main thread for 10,000
/// tracks, every time the list reloads (including after each batch of a scan). NSTableView asks
/// its data source only for the rows on screen, so a reload costs the same at any size.
///
/// Double-click or Return plays the list from that row; Space plays or pauses; ⌘I opens Get
/// Info. Clicking a header sorts by it (the rows arrive sorted from the database). The header's
/// menu shows and hides columns, and the layout is saved.
///
/// Rows can be dragged onto a playlist in the sidebar to add them. In a playlist, they can
/// also be dragged into a new order (while it's sorted by its own order), and Delete removes
/// them from the playlist.
struct TrackTable: NSViewRepresentable {
    let app: AppState
    let rows: TrackRows
    /// The playlist the rows are, if they are one.
    var playlist: Int64?
    @Binding var sort: TrackSort
    var acceptsRequestedFocus = true
    var allowsReordering = true
    var centersNowPlaying = false

    var inPlaylist: Bool { playlist != nil }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let table = KeyHandlingTableView()
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = TrackColumn.rowHeight
        table.intercellSpacing = NSSize(width: 6, height: 0)
        for column in TrackColumn.allCases {
            table.addTableColumn(column.makeTableColumn())
        }
        table.dataSource = coordinator
        table.delegate = coordinator
        table.target = coordinator
        table.doubleAction = #selector(Coordinator.doubleClicked(_:))
        table.onReturn = { [weak coordinator] in coordinator?.playSelection() }
        table.onEnqueue = { [weak coordinator] next in coordinator?.enqueueSelection(next: next) }
        table.onMove = { [weak coordinator] step in coordinator?.moveSelection(by: step) ?? false }
        table.onDelete = { [weak coordinator] in coordinator?.removeSelectionFromPlaylist() }
        table.onGetInfo = { [weak coordinator] in coordinator?.getInfoForSelection() }
        table.registerForDraggedTypes([Coordinator.rowType])
        // Within the window: reordering a playlist, or adding to one in the sidebar. Not out of it.
        table.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)

        let rowMenu = NSMenu()
        rowMenu.delegate = coordinator
        table.menu = rowMenu
        let headerMenu = NSMenu()
        headerMenu.delegate = coordinator
        table.headerView?.menu = headerMenu
        coordinator.headerMenu = headerMenu

        // Column widths, order, and visibility persist under this name. (v2 added the
        // now-playing column; a layout saved before it would put it anywhere.)
        table.autosaveName = "TrackTable.v2"
        table.autosaveTableColumns = true

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        // A layout saved before the artwork column existed leaves it last; it belongs second.
        let placed = "TrackTable.artworkColumnPlaced"
        if !UserDefaults.standard.bool(forKey: placed) {
            let index = table.column(withIdentifier: NSUserInterfaceItemIdentifier(TrackColumn.artwork.rawValue))
            if index > 1 { table.moveColumn(index, toColumn: 1) }
            UserDefaults.standard.set(true, forKey: placed)
        }
        let cloudPlaced = "TrackTable.cloudColumnPlaced"
        if !UserDefaults.standard.bool(forKey: cloudPlaced) {
            let index = table.column(withIdentifier: NSUserInterfaceItemIdentifier(TrackColumn.cloud.rawValue))
            if index > 2 { table.moveColumn(index, toColumn: 2) }
            UserDefaults.standard.set(true, forKey: cloudPlaced)
        }
        coordinator.table = table
        coordinator.applyResizingMasks(in: table)
        coordinator.fitRowHeight(in: table)
        // Auto-sized columns share out the width again when it changes (a window resized, the
        // inspector opened), from the widths last measured.
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.widthChanged(_:)),
                                               name: NSView.frameDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        // Reading these here makes SwiftUI call this again when they change.
        // Library paths are canonical, as is what the library queues; a file opened from
        // elsewhere just matches no row.
        let playing = app.currentURL.map { LibraryPaths.normalized($0.path) }
        let isPlaying = app.player.state == .playing
        let waiting: Set<TrackInfo.ID> = app.waitingToPlayID.map { [$0] } ?? []
        context.coordinator.update(self, playing: playing, isPlaying: isPlaying, waiting: waiting)
        let request = app.contentFocusRequests
        if acceptsRequestedFocus, request > context.coordinator.contentFocusRequest, let table = context.coordinator.table {
            context.coordinator.contentFocusRequest = request
            let app = app
            Task { @MainActor [weak table] in
                guard let table, let window = table.window, window.isKeyWindow,
                      window.attachedSheet == nil, !table.isHiddenOrHasHiddenAncestor,
                      !(window.firstResponder is NSText), app.fullView == nil,
                      request == app.contentFocusRequests, app.claimContentFocus() else { return }
                window.makeFirstResponder(table)
                if table.selectedRow < 0, table.numberOfRows > 0 {
                    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                    table.scrollRowToVisible(0)
                }
            }
        }
    }

    // MARK: -

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var contentFocusRequest = 0
        weak var table: NSTableView?
        weak var headerMenu: NSMenu?
        private var config: TrackTable?
        private var tracks: [TrackInfo] = []
        /// Playlist positions, by row id.
        private var positions: [TrackInfo.ID: Int] = [:]
        private var rows: TrackRows?
        private var playing: String?
        private var needsPlayingCenter = false
        private var isPlaying = false
        private var waiting: Set<TrackInfo.ID> = []
        private var settingSort = false
        /// Columns fit their contents after every change to the list (header menu › Auto-Size Columns).
        private var autoSizesColumns = UserDefaults.standard.bool(forKey: Coordinator.autoSizeKey) {
            didSet { UserDefaults.standard.set(autoSizesColumns, forKey: Coordinator.autoSizeKey) }
        }
        private var fitting = false
        /// The songs (in any order) and columns the widths were last fitted to: a re-sort can't
        /// change them, so it skips the measuring.
        private var fittedFor: (count: Int, idSum: Int64, columns: [String])?
        /// The widths the shown columns other than Title were last measured to need, by identifier.
        private var fittedWidths: [String: CGFloat] = [:]
        static let autoSizeKey = "autoSizeColumns"
        /// Playlist rows being dragged within the table: their playlist item ids.
        static let rowType = NSPasteboard.PasteboardType("dev.miniamp.playlist-items")

        func update(_ config: TrackTable, playing: String?, isPlaying: Bool, waiting: Set<TrackInfo.ID>) {
            let playingChanged = playing != self.playing || config.centersNowPlaying != self.config?.centersNowPlaying
            self.config = config
            guard let table else { return }

            let rowsChanged = config.rows !== rows
            if playingChanged { needsPlayingCenter = config.centersNowPlaying && playing != nil }
            if rowsChanged {
                rows = config.rows
                let selected = Set(table.selectedRowIndexes.map { tracks[$0].id })
                tracks = config.rows.tracks
                positions = config.inPlaylist
                    ? Dictionary(tracks.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { a, _ in a }) : [:]
                self.playing = playing
                self.isPlaying = isPlaying
                self.waiting = waiting
                refillRows(in: table)
                if autoSizesColumns { fitAllColumns(in: table, unlessUnchanged: true) }
                let rows = IndexSet(tracks.indices.filter { selected.contains(tracks[$0].id) })
                if rows != table.selectedRowIndexes { table.selectRowIndexes(rows, byExtendingSelection: false) }
            } else {
                // Offscreen cells pick up current state when created. Avoid scanning
                // the library twice on every pause, resume or song change.
                let oldPlaying = self.playing
                let barsChanged = playingChanged || isPlaying != self.isPlaying
                let changedDownloads = waiting.symmetricDifference(self.waiting)
                self.playing = playing
                self.isPlaying = isPlaying
                self.waiting = waiting
                if barsChanged || !changedDownloads.isEmpty {
                    table.enumerateAvailableRowViews { _, row in
                        guard tracks.indices.contains(row) else { return }
                        let info = tracks[row]
                        if changedDownloads.contains(info.id) ||
                            (barsChanged && (isCurrent(info) || info.track.path == oldPlaying)) {
                            refill(row: row, in: table)
                        }
                    }
                }
            }

            // Dragging up or down a playlist in its own order moves rows; elsewhere it selects
            // them, and a drag sideways (to a playlist in the sidebar) carries them.
            if table.verticalMotionCanBeginDrag != canReorder { table.verticalMotionCanBeginDrag = canReorder }

            let descriptors = TrackColumn.sortDescriptors(for: config.sort)
            if table.sortDescriptors != descriptors {
                settingSort = true
                table.sortDescriptors = descriptors
                settingSort = false
            }

            if needsPlayingCenter, playingChanged || rowsChanged {
                Task { @MainActor [weak self] in self?.centerNowPlaying() }
            }
        }

        private func centerNowPlaying() {
            guard needsPlayingCenter, let table, let scroll = table.enclosingScrollView,
                  let row = tracks.firstIndex(where: isCurrent) else { return }
            let clip = scroll.contentView
            var bounds = clip.bounds
            let rowCenter = table.convert(NSPoint(x: 0, y: table.rect(ofRow: row).midY), to: clip)
            bounds.origin.y = rowCenter.y - bounds.height / 2
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
            needsPlayingCenter = false
        }

        /// Shows new contents without reloadData, which throws away every row view and builds
        /// new ones (about 100 ms for a screenful). The views that exist are filled in place;
        /// rows scrolled to later get theirs from tableView(_:viewFor:row:).
        private func refillRows(in table: NSTableView) {
            table.noteNumberOfRowsChanged()
            table.enumerateAvailableRowViews { _, row in
                guard row < tracks.count else { return }
                refill(row: row, in: table)
            }
        }

        private func refill(row: Int, in table: NSTableView) {
            guard row < tracks.count else { return }
            let info = tracks[row]
            for (index, tableColumn) in table.tableColumns.enumerated() where !tableColumn.isHidden {
                guard let column = TrackColumn(rawValue: tableColumn.identifier.rawValue),
                      let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? TrackCell
                else { continue }
                cell.show(info, column: column, position: positions[info.id], isCurrent: isCurrent(info),
                          isPlaying: isPlaying, isWaiting: waiting.contains(info.id), artwork: config?.app.library?.artwork)
            }
        }

        /// Taller rows while the artwork column shows.
        func fitRowHeight(in table: NSTableView) {
            let artwork = table.tableColumns.first { $0.identifier.rawValue == TrackColumn.artwork.rawValue }
            let height = artwork?.isHidden == false ? TrackColumn.rowHeightWithArtwork : TrackColumn.rowHeight
            if table.rowHeight != height { table.rowHeight = height }
        }

        private func isCurrent(_ info: TrackInfo) -> Bool {
            guard let playing else { return false }
            return info.track.path.utf8.elementsEqual(playing.utf8)
        }

        // MARK: Data source and delegate

        func numberOfRows(in tableView: NSTableView) -> Int { tracks.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, let column = TrackColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }
            let cell = tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? TrackCell
                ?? TrackCell(column: column)
            let info = tracks[row]
            cell.show(info, column: column, position: positions[info.id],
                      isCurrent: isCurrent(info), isPlaying: isPlaying, isWaiting: waiting.contains(info.id),
                      artwork: config?.app.library?.artwork)
            return cell
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !settingSort, let config, let first = tableView.sortDescriptors.first,
                  let column = first.key.flatMap(TrackColumn.init(rawValue:)) else { return }
            guard var sortColumn = column.sortColumn else { return }
            if sortColumn == .albumOrder, config.inPlaylist { sortColumn = .playlistOrder }
            let sort = TrackSort(sortColumn, ascending: first.ascending)
            if sort != config.sort { config.sort = sort }
        }

        /// The now-playing column stays first.
        func tableView(_ tableView: NSTableView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool {
            let playing = NSUserInterfaceItemIdentifier(TrackColumn.playing.rawValue)
            return tableView.tableColumns[columnIndex].identifier != playing && newColumnIndex != 0
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            tracks[row].track.title
        }

        // MARK: Actions

        // MARK: Playlist order

        /// Rows can be dropped back into the table only where that means something: in a
        /// playlist shown in its own order.
        private var canReorder: Bool {
            guard let config, config.inPlaylist else { return false }
            return config.allowsReordering && config.sort == TrackSort(.playlistOrder)
        }

        /// Any row can be dragged to a playlist in the sidebar (as its file); in a playlist in
        /// its own order, also within the table.
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            let entry = NSPasteboardItem()
            entry.setString(tracks[row].track.url.absoluteString, forType: .fileURL)
            if canReorder, let item = tracks[row].playlistItemId { entry.setString(String(item), forType: Self.rowType) }
            return entry
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                       willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            config?.app.draggedTracks = rowIndexes.map { tracks[$0] }
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                       endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            config?.app.draggedTracks = nil
        }

        func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
            guard canReorder, info.draggingSource as? NSTableView === tableView,
                  info.draggingPasteboard.availableType(from: [Self.rowType]) != nil else { return [] }
            if operation == .on { tableView.setDropRow(row, dropOperation: .above) }
            return .move
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                       dropOperation: NSTableView.DropOperation) -> Bool {
            guard canReorder, let playlist = config?.playlist, let library = config?.app.library else { return false }
            let items = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: Self.rowType).flatMap(Int64.init) }
            guard !items.isEmpty else { return false }
            reorder(items, to: row, playlist: playlist, library: library, table: tableView)
            return true
        }

        func moveSelection(by step: Int) -> Bool {
            guard canReorder, let table, let playlist = config?.playlist, let library = config?.app.library else {
                return false
            }
            let rows = table.selectedRowIndexes
            guard let first = rows.first, let last = rows.last else { return true }
            let destination = step < 0 ? first - 1 : last + 2
            guard (0...tracks.count).contains(destination) else { return true }
            let items = rows.compactMap { tracks[$0].playlistItemId }
            if !items.isEmpty { reorder(items, to: destination, playlist: playlist, library: library, table: table) }
            return true
        }

        private func reorder(_ items: [Int64], to row: Int, playlist: Int64, library: Library, table: NSTableView) {
            // Show the order immediately. The reload after the write brings the same order.
            let moving = Set(items)
            let moved = tracks.filter { $0.playlistItemId.map(moving.contains) ?? false }
            var rest = tracks.filter { !($0.playlistItemId.map(moving.contains) ?? false) }
            let at = row - tracks[..<min(row, tracks.count)].filter { $0.playlistItemId.map(moving.contains) ?? false }.count
            rest.insert(contentsOf: moved, at: at)
            showLocally(rest, in: table)
            table.selectRowIndexes(IndexSet(at..<(at + moved.count)), byExtendingSelection: false)
            table.scrollRowToVisible(at)
            config?.app.perform { try await library.movePlaylistItems(items, in: playlist, to: row) }
        }

        func removeSelectionFromPlaylist() {
            guard let table, let config, let playlist = config.playlist, let library = config.app.library else { return }
            let rows = table.selectedRowIndexes
            remove(rows.map { tracks[$0] }, from: playlist, library: library, in: table)
        }

        private func remove(_ chosen: [TrackInfo], from playlist: Int64, library: Library, in table: NSTableView) {
            let items = chosen.compactMap(\.playlistItemId)
            guard !items.isEmpty else { return }
            let gone = Set(items)
            let first = tracks.firstIndex { $0.playlistItemId.map(gone.contains) ?? false } ?? 0
            showLocally(tracks.filter { !($0.playlistItemId.map(gone.contains) ?? false) }, in: table)
            if !tracks.isEmpty { table.selectRowIndexes([min(first, tracks.count - 1)], byExtendingSelection: false) }
            config?.app.perform { try await library.removeFromPlaylist(playlist, itemIds: items) }
        }

        /// Shows an edit before the database has it. Positions follow the new order.
        private func showLocally(_ new: [TrackInfo], in table: NSTableView) {
            tracks = new
            positions = Dictionary(tracks.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { a, _ in a })
            table.deselectAll(nil)
            table.reloadData()
        }

        func getInfoForSelection() {
            guard let table else { return }
            let chosen = table.selectedRowIndexes.map { tracks[$0] }
            config?.app.editTags(of: chosen)
        }

        @objc func doubleClicked(_ sender: NSTableView) {
            guard sender.clickedRow >= 0 else { return }
            config?.app.play(tracks, from: tracks[sender.clickedRow].id)
        }

        func playSelection() {
            guard let row = table?.selectedRow, row >= 0 else { return }
            config?.app.play(tracks, from: tracks[row].id)
        }

        func enqueueSelection(next: Bool) {
            guard let table else { return }
            config?.app.enqueue(table.selectedRowIndexes.map { tracks[$0] }, next: next)
        }

        // MARK: Menus

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            if menu === headerMenu { return fillHeaderMenu(menu) }
            guard let table else { return }
            // The clicked row, or the selection if the click was inside it.
            var rows = table.selectedRowIndexes
            if table.clickedRow >= 0, !rows.contains(table.clickedRow) { rows = [table.clickedRow] }
            let chosen = rows.map { tracks[$0] }
            guard !chosen.isEmpty else { return }
            menu.addItem(item("Play") { [self] in config?.app.play(chosen.count > 1 ? chosen : tracks, from: chosen.first?.id) })
            menu.addItem(item("Shuffle") { [self] in config?.app.play(chosen.count > 1 ? chosen : tracks, from: nil, shuffled: true) })
            let playable = !chosen.allSatisfy(\.track.isEvicted)
            for (title, next) in [("Play Next", true), ("Play Last", false)] {
                let entry = item(title) { [self] in config?.app.enqueue(chosen, next: next) }
                if !playable { entry.action = nil }
                menu.addItem(entry)
            }
            menu.addItem(.separator())
            if let app = config?.app, app.library != nil {
                let favorite = app.favoriteAction(chosen)
                menu.addItem(item(favorite.title, favorite.run))
                let local = chosen.filter { !$0.track.isEvicted }
                let info = item("Get Info…") { app.editTags(of: local) }
                info.keyEquivalent = "i"
                info.isEnabled = !local.isEmpty
                if local.isEmpty { info.action = nil }
                menu.addItem(info)
                menu.addItem(addToPlaylistItem(chosen, app: app))
                let analyze = item("Analyze Loudness") { app.analyzeLoudness(of: local) }
                if local.isEmpty || app.library?.loudnessProgress != nil { analyze.action = nil }
                menu.addItem(analyze)
                if let playlist = config?.playlist, let library = app.library {
                    menu.addItem(item("Remove from Playlist") { [self] in
                        guard let table = self.table else { return }
                        remove(chosen, from: playlist, library: library, in: table)
                    })
                }
                menu.addItem(.separator())
            }
            if chosen.count == 1, let info = chosen.first, let app = config?.app {
                if info.track.albumId != nil { menu.addItem(item("Go to Album") { app.showAlbum(of: info) }) }
                if info.track.artistId != nil { menu.addItem(item("Go to Artist") { app.showArtist(credit: info.track.artistId) }) }
                menu.addItem(.separator())
            }
            if chosen.contains(where: \.track.isEvicted) {
                menu.addItem(item("Download from iCloud") { [self] in config?.app.download(chosen.map(\.track)) })
            }
            menu.addItem(item("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(chosen.map(\.track.url))
            })
        }

        private func addToPlaylistItem(_ chosen: [TrackInfo], app: AppState) -> NSMenuItem {
            let submenu = NSMenu()
            submenu.addItem(item("New Playlist from Selection") { app.newPlaylist(with: chosen) })
            let others = app.playlists.filter { $0.id != config?.playlist }
            if !others.isEmpty { submenu.addItem(.separator()) }
            for playlist in others {
                submenu.addItem(item(playlist.name) { app.add(chosen, toPlaylist: playlist.id) })
            }
            let entry = NSMenuItem(title: "Add to Playlist", action: nil, keyEquivalent: "")
            entry.submenu = submenu
            return entry
        }

        private func fillHeaderMenu(_ menu: NSMenu) {
            guard let table else { return }
            // The column under the right-click, if any.
            var clicked: NSTableColumn?
            if let header = table.headerView, let event = NSApp.currentEvent {
                let index = header.column(at: header.convert(event.locationInWindow, from: nil))
                if index >= 0, table.tableColumns[index].identifier.rawValue != TrackColumn.playing.rawValue {
                    clicked = table.tableColumns[index]
                }
            }
            if let clicked {
                menu.addItem(item("Size Column to Fit") { [self] in
                    fit(clicked, in: table)
                })
            }
            menu.addItem(item("Size All Columns to Fit") { [self] in fitAllColumns(in: table) })
            let auto = item("Auto-Size Columns") { [self] in
                autoSizesColumns.toggle()
                applyResizingMasks(in: table)
                if autoSizesColumns { fitAllColumns(in: table) }
            }
            auto.state = autoSizesColumns ? .on : .off
            menu.addItem(auto)
            menu.addItem(.separator())
            for tableColumn in table.tableColumns {
                guard let column = TrackColumn(rawValue: tableColumn.identifier.rawValue), column.isOptional else { continue }
                let entry = item(column.menuTitle) { [self] in
                    tableColumn.isHidden.toggle()
                    if column == .artwork { fitRowHeight(in: table) }
                    if autoSizesColumns { fitAllColumns(in: table) }
                }
                entry.state = tableColumn.isHidden ? .off : .on
                menu.addItem(entry)
            }
        }

        // MARK: Column sizing

        /// Double-clicking a column's divider.
        func tableView(_ tableView: NSTableView, sizeToFitWidthOfColumn column: Int) -> CGFloat {
            let tableColumn = tableView.tableColumns[column]
            guard let kind = TrackColumn(rawValue: tableColumn.identifier.rawValue) else { return tableColumn.width }
            return ColumnFitter.width(kind, tableColumn, tracks: tracks, positions: positions)
        }

        @objc func widthChanged(_ notification: Notification) {
            guard autoSizesColumns, let table else { return }
            distributeWidths(in: table)
        }

        /// Dragging a column's edge by hand turns auto-sizing off, so the width sticks. (Not
        /// resizing the window, which drags too.)
        func tableViewColumnDidResize(_ notification: Notification) {
            guard autoSizesColumns, !fitting, NSApp.currentEvent?.type == .leftMouseDragged, let table,
                  !(table.window?.inLiveResize ?? false) else { return }
            autoSizesColumns = false
            applyResizingMasks(in: table)
        }

        func applyResizingMasks(in table: NSTableView) {
            for tableColumn in table.tableColumns {
                guard let kind = TrackColumn(rawValue: tableColumn.identifier.rawValue) else { continue }
                tableColumn.resizingMask = kind.resizingMask(autoSized: autoSizesColumns)
            }
        }

        private func fit(_ tableColumn: NSTableColumn, in table: NSTableView) {
            guard let kind = TrackColumn(rawValue: tableColumn.identifier.rawValue) else { return }
            fitting = true
            tableColumn.width = ColumnFitter.width(kind, tableColumn, tracks: tracks, positions: positions)
            fitting = false
        }

        /// Every shown column fits its contents, and Title takes whatever width is left.
        static let textColumnFitLimit: CGFloat = 260

        private func fitAllColumns(in table: NSTableView, unlessUnchanged: Bool = false) {
            let shown = table.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue)
            let key = (count: tracks.count, idSum: tracks.reduce(Int64(0)) { $0 &+ $1.id }, columns: shown)
            if unlessUnchanged, let fittedFor, fittedFor.count == key.count, fittedFor.idSum == key.idSum,
               fittedFor.columns == key.columns { return }
            fittedFor = key
            fittedWidths = [:]
            for tableColumn in table.tableColumns where !tableColumn.isHidden {
                guard let kind = TrackColumn(rawValue: tableColumn.identifier.rawValue), kind != .title, kind != .playing else { continue }
                var width = ColumnFitter.width(kind, tableColumn, tracks: tracks, positions: positions)
                // One long credit ("A, B, C & D") shouldn't take Title's room.
                if Self.yieldingColumns.contains(kind) { width = min(width, Self.textColumnFitLimit) }
                fittedWidths[tableColumn.identifier.rawValue] = width
            }
            distributeWidths(in: table)
        }

        /// Artist, Album, and Genre give up width before anything is pushed out of view; then
        /// Quality, whose text truncates sooner.
        static let yieldingColumns: Set<TrackColumn> = [.artist, .album, .genre]
        static let yieldingTiers: [Set<TrackColumn>] = [yieldingColumns, [.quality]]

        /// Lays the measured widths out across the table's width. Title takes what's left and
        /// truncates, rather than growing to its longest title (one long "… (feat. …) (Album
        /// Version)" pushed every other column out of view). When even its narrowest won't fit,
        /// Artist, Album, and Genre shrink, each by its share of the width they can spare.
        private func distributeWidths(in table: NSTableView) {
            guard let scroll = table.enclosingScrollView else { return }
            let spacing = table.intercellSpacing.width
            let shown = table.tableColumns.filter { !$0.isHidden }
            guard let title = shown.first(where: { $0.identifier.rawValue == TrackColumn.title.rawValue }) else { return }
            var others = shown.filter { $0 !== title }.map { ($0, fittedWidths[$0.identifier.rawValue] ?? $0.width) }
            let available = scroll.contentSize.width - spacing
            let used = others.reduce(0) { $0 + $1.1 + spacing }
            var excess = used + title.minWidth - available
            for tier in Self.yieldingTiers where excess > 0 {
                let yielding = others.indices.filter {
                    TrackColumn(rawValue: others[$0].0.identifier.rawValue).map(tier.contains) ?? false
                }
                let slack = yielding.reduce(0) { $0 + max(others[$1].1 - others[$1].0.minWidth, 0) }
                guard slack > 0 else { continue }
                let share = min(excess / slack, 1)
                for i in yielding { others[i].1 -= max(others[i].1 - others[i].0.minWidth, 0) * share }
                excess -= slack * share
            }
            fitting = true
            defer { fitting = false }
            for (column, width) in others where abs(column.width - width) > 0.5 { column.width = width }
            let width = min(max(available - others.reduce(0) { $0 + $1.1 + spacing }, title.minWidth), title.maxWidth)
            if abs(width - title.width) > 0.5 { title.width = width }
        }

        private func item(_ title: String, _ action: @escaping @MainActor () -> Void) -> NSMenuItem {
            let item = ClosureMenuItem(title: title, action: action)
            return item
        }
    }
}

/// One cell: a text field, plus the playing bars, artwork, or cloud status when needed.
///
/// Laid out by frame, not Auto Layout: a screenful of constraint-based cells took ~40 ms to
/// create and as long again to solve.
private final class TrackCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var cloud: CloudStatusView?
    /// The playing column's bars, made the first time this cell shows the song playing.
    private var bars: PlayingBarsView?
    /// The artwork column's cover, while it loads.
    private var artworkKey: String?
    /// The title of the song playing: in the accent colour, unless the row is selected.
    private var isCurrentTitle = false

    private let column: TrackColumn

    init(column: TrackColumn) {
        self.column = column
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(column.rawValue)
        label.lineBreakMode = .byTruncatingTail
        label.alignment = column.alignment
        label.cell?.truncatesLastVisibleLine = true
        icon.isHidden = true
        icon.imageScaling = .scaleProportionallyDown
        textField = label
        imageView = icon
        addSubview(icon)
        addSubview(label)
        label.font = column.font
        label.textColor = column.textColor
        if column == .cloud {
            let view = CloudStatusView()
            addSubview(view)
            cloud = view
        }
        if column == .artwork {
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.wantsLayer = true
            icon.layer?.cornerRadius = Theme.Radius.small
            icon.layer?.masksToBounds = true
            icon.isHidden = false
        }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyTitleColour() }
    }

    private func applyTitleColour() {
        guard column == .title else { return }
        label.textColor = isCurrentTitle && backgroundStyle != .emphasized ? .controlAccentColor : column.textColor
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        if let cloud {
            cloud.frame = bounds
            return
        }
        if column == .artwork {
            let side = TrackColumn.artworkSide
            icon.frame = NSRect(x: ((bounds.width - side) / 2).rounded(), y: ((bounds.height - side) / 2).rounded(),
                                width: side, height: side)
            label.frame = .zero
            return
        }
        if column == .playing {
            let side: CGFloat = 14
            icon.frame = NSRect(x: ((bounds.width - side) / 2).rounded(), y: ((bounds.height - side) / 2).rounded(),
                                width: side, height: side)
            bars?.frame = NSRect(x: ((bounds.width - side) / 2).rounded(), y: ((bounds.height - 12) / 2).rounded(),
                                 width: side, height: 12)
            label.frame = .zero
            return
        }
        let height = label.intrinsicContentSize.height
        let y = ((bounds.height - height) / 2).rounded()
        let x: CGFloat = 2
        label.frame = NSRect(x: x, y: y, width: max(bounds.width - x - 2, 0), height: height)
    }

    func show(_ info: TrackInfo, column: TrackColumn, position: Int?, isCurrent: Bool, isPlaying: Bool, isWaiting: Bool,
              artwork: ArtworkCache?) {
        if let cloud { return cloud.show(info.track, waiting: isWaiting) }
        if column == .artwork { return showArtwork(info.track.artworkKey, from: artwork) }
        if column == .title, isCurrentTitle != isCurrent {
            isCurrentTitle = isCurrent
            label.font = isCurrent ? Theme.Typography.playingTrackTitle : column.font
            applyTitleColour()
        }
        if column == .playing {
            if isCurrent, bars == nil {
                let bars = PlayingBarsView()
                addSubview(bars)
                self.bars = bars
                needsLayout = true
            }
            bars?.isHidden = !isCurrent
            bars?.isPlaying = isCurrent && isPlaying
            toolTip = isCurrent ? (isPlaying ? "Now playing" : "Paused") : nil
            return
        }
        let text = column.text(info, position: position)
        if label.stringValue != text { label.stringValue = text }
    }

    private func showArtwork(_ key: String?, from artwork: ArtworkCache?) {
        guard key != artworkKey || icon.image == nil else { return }
        artworkKey = key
        guard let key, let artwork else {
            icon.image = Self.placeholder
            return
        }
        if let image = ArtworkImages.shared.cached(key, .small) {
            icon.image = image
            return
        }
        icon.image = Self.placeholder
        Task { @MainActor [weak self] in
            let image = await ArtworkImages.shared.image(for: key, size: .small, in: artwork)
            guard let self, self.artworkKey == key else { return }
            self.icon.image = image ?? Self.placeholder
        }
    }

    private static let placeholder: NSImage? = {
        let image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
        return image?.withSymbolConfiguration(.init(paletteColors: [.tertiaryLabelColor]))
    }()

}

/// Only materialized table cells request metadata. Never read audio to determine availability.
private final class CloudStatusView: NSView {
    private let button = NSButton()
    private let spinner = NSProgressIndicator()
    private var url: URL?
    private var observation: Task<Void, Never>?
    private var waiting = false
    private var evicted = false
    private var requestError: String?
    private var requestID = UUID()

    override init(frame: NSRect) {
        super.init(frame: frame)
        button.title = ""
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(download)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        addSubview(button)
        addSubview(spinner)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        button.frame = bounds
        spinner.frame = NSRect(x: bounds.midX - 8, y: bounds.midY - 8, width: 16, height: 16)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        observe()
    }

    @objc private func visibilityChanged() { observe() }

    override func viewDidHide() {
        super.viewDidHide()
        observation?.cancel()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        observe()
    }

    func show(_ track: Track, waiting: Bool) {
        if url == track.url, evicted == track.isEvicted, self.waiting == waiting { return }
        if url != track.url { requestError = nil }
        url = track.url
        evicted = track.isEvicted
        self.waiting = waiting
        observe()
    }

    private func observe(request: Bool = false) {
        observation?.cancel()
        guard let url, window?.occlusionState.contains(.visible) == true,
              !isHiddenOrHasHiddenAncestor else { return }
        if request || waiting { render(.downloading) }
        else if evicted { render(.remote) }
        else { render(.local) }
        observation = Task { [weak self, evicted] in
            try? await Task.sleep(for: .milliseconds(request ? 800 : 100))
            var remoteDelay = 3
            while !Task.isCancelled {
                guard let status = await CloudFiles.status(at: url, fallbackEvicted: evicted),
                      !Task.isCancelled, self != nil else { return }
                if status == .remote, let error = self?.requestError {
                    self?.render(.failed(error))
                } else {
                    if status == .downloaded || status == .progress(100) { self?.requestError = nil }
                    self?.render(status)
                }
                // The library watcher refreshes local rows after eviction.
                if status == .local || status == .downloaded { return }
                // FSEvents reports completed downloads. Back off for unchanged
                // cloud placeholders, but keep active downloads responsive.
                let delay: Int
                switch status {
                case .remote: delay = self?.waiting == true ? 1 : remoteDelay
                case .failed: delay = remoteDelay
                default: delay = 1
                }
                remoteDelay = delay > 1 ? min(30, remoteDelay * 2) : 3
                try? await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(250))
            }
        }
    }

    @objc private func download() {
        guard let url else { return }
        requestError = nil
        let id = UUID()
        requestID = id
        CloudFiles.startDownloading(url) { [weak self] message in
            guard self?.url == url, self?.requestID == id else { return }
            self?.requestError = message
            self?.render(.failed(message))
        }
        observe(request: true)
    }

    private func render(_ status: CloudFiles.Status) {
        spinner.stopAnimation(nil)
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        button.isHidden = status == .local
        button.isEnabled = status == .remote
        switch status {
        case .local: toolTip = nil
        case .remote:
            toolTip = "Not downloaded. Click to download."
            button.image = NSImage(systemSymbolName: "icloud.and.arrow.down", accessibilityDescription: toolTip)
        case .failed(let message):
            button.isEnabled = true
            toolTip = "\(message) Click to retry."
            button.image = NSImage(systemSymbolName: "exclamationmark.icloud", accessibilityDescription: toolTip)
        case .progress(let percent):
            button.isHidden = true
            spinner.isIndeterminate = false
            spinner.isDisplayedWhenStopped = true
            spinner.doubleValue = percent
            toolTip = "Downloading \(Int(percent))%"
            spinner.setAccessibilityLabel(toolTip)
        case .downloading:
            button.isHidden = true
            spinner.startAnimation(nil)
            toolTip = waiting ? "Downloading. Plays when ready." : "Downloading"
            spinner.setAccessibilityLabel(toolTip)
        case .downloaded:
            toolTip = "Downloaded"
            button.image = NSImage(systemSymbolName: "checkmark.icloud", accessibilityDescription: toolTip)
        }
        button.setAccessibilityLabel(toolTip)
    }
}

/// Return plays the selection and Space plays or pauses, as in the rest of the window. Delete
/// (in a playlist) removes the selection from it; ⌘I opens Get Info.
private final class KeyHandlingTableView: NSTableView {
    var onReturn: (() -> Void)?
    var onEnqueue: ((Bool) -> Void)?
    var onMove: ((Int) -> Bool)?
    var onDelete: (() -> Void)?
    var onGetInfo: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers
        if key == "\r" || key == "\u{3}" {
            switch modifiers {
            case []:
                if !event.isARepeat { onReturn?() }
                return
            case .option, [.option, .shift]:
                if !event.isARepeat { onEnqueue?(modifiers == .option) }
                return
            default: break
            }
        }
        switch (key, modifiers) {
        case ("\u{7F}", []), ("\u{F728}", []): if !event.isARepeat { onDelete?() }
        case ("i", .command): if !event.isARepeat { onGetInfo?() }
        case ("\u{F700}", .option):
            if event.isARepeat || onMove?(-1) == true { return }
            super.keyDown(with: event)
        case ("\u{F701}", .option):
            if event.isARepeat || onMove?(1) == true { return }
            super.keyDown(with: event)
        default: super.keyDown(with: event)
        }
    }

    /// ⌘I reaches the table as a key equivalent before it's a key press.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers == "i", window?.firstResponder === self {
            onGetInfo?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// A menu item that runs a closure.
@MainActor
private final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, action: @escaping @MainActor () -> Void) {
        run = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run() }
}
