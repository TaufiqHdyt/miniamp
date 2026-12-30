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
