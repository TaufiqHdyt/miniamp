/// Play order over a list of items, with shuffle and repeat. Pure value type; Player drives it.
public struct PlayQueue<Item: Sendable & Equatable>: Sendable, Equatable {
    public enum Repeat: String, Sendable, CaseIterable, Codable {
        case off, all, one
    }

    public private(set) var items: [Item]
    /// Play order: indices into `items`. Natural order (with any edits) unless shuffled.
    public private(set) var order: [Int]
    /// Index into `order` of the current item; nil when empty.
    public private(set) var position: Int?
    public private(set) var isShuffled = false
    public var repeatMode: Repeat = .off
    /// The order unshuffled: what `order` goes back to when shuffle is turned off. Songs added
    /// or moved later are where they were put; removed ones are gone.
    ///
    /// An item keeps its index in `items` for as long as the queue lasts (the player tags
    /// what it has scheduled by it), so adding appends to `items` and removing only takes the
    /// index out of the orders.
    private var natural: [Int]

    public init(_ items: [Item] = [], startAt index: Int = 0) {
        self.items = items
        order = Array(items.indices)
        natural = order
        position = items.isEmpty ? nil : min(max(index, 0), items.count - 1)
    }

    public var isEmpty: Bool { items.isEmpty }

    /// Index into `items` of the current item.
    public var currentIndex: Int? { position.map { order[$0] } }
    public var current: Item? { currentIndex.map { items[$0] } }

    /// The order position that plays after the current one.
    ///
    /// `automatic` is the end-of-track case, where repeat-one replays the same item. A user's
    /// "next" skips ahead even in repeat-one, and wraps around in either repeat mode.
    public func upcoming(automatic: Bool) -> Int? {
        guard let position else { return nil }
        if automatic && repeatMode == .one { return position }
        if position + 1 < order.count { return position + 1 }
        return repeatMode == .off ? nil : 0
    }

    public func item(atPosition p: Int) -> Item { items[order[p]] }

    /// Moves to the next item. Returns false at the end of the queue with repeat off.
    @discardableResult
    public mutating func advance(automatic: Bool) -> Bool {
        guard let next = upcoming(automatic: automatic) else { return false }
        position = next
        return true
    }

    /// Moves to the previous item, wrapping to the end when repeating. Returns false at the start.
    @discardableResult
    public mutating func goBack() -> Bool {
        guard let position else { return false }
        if position > 0 {
            self.position = position - 1
            return true
        }
        guard repeatMode != .off, order.count > 1 else { return false }
        self.position = order.count - 1
        return true
    }

    /// Jumps to an order position, as returned by `upcoming(automatic:)`.
    public mutating func move(toPosition p: Int) {
        precondition(order.indices.contains(p))
        position = p
    }

    /// Jumps to an item by its index in `items`.
    public mutating func jump(toItem index: Int) {
        guard let p = order.firstIndex(of: index) else { return }
        position = p
    }

    /// Shuffling keeps the current item playing and puts it first, so everything else plays
    /// once before the order repeats. Unshuffling restores natural order at the current item.
    public mutating func setShuffle<R: RandomNumberGenerator>(_ on: Bool, using rng: inout R) {
        guard on != isShuffled else { return }
        isShuffled = on
        let current = currentIndex
        if on {
            var rest = natural.filter { $0 != current }
            rest.shuffle(using: &rng)
            order = (current.map { [$0] } ?? []) + rest
            position = order.isEmpty ? nil : 0
        } else {
            order = natural
            position = current.flatMap { order.firstIndex(of: $0) }
        }
    }

    public mutating func setShuffle(_ on: Bool) {
        var rng = SystemRandomNumberGenerator()
        setShuffle(on, using: &rng)
    }

    // MARK: Editing

    /// Adds `new` right after the current item (Play Next) or at the end (Play Last), in the
    /// order given, shuffled or not. An empty queue starts at the first of them.
    public mutating func insert(_ new: [Item], next: Bool) {
        guard !new.isEmpty else { return }
        let added = Array(items.count ..< items.count + new.count)
        items += new
        guard let position else {
            order = added
            natural = added
            self.position = 0
            return
        }
        if next {
            let current = order[position]
            order.insert(contentsOf: added, at: position + 1)
            natural.insert(contentsOf: added, at: (natural.firstIndex(of: current) ?? natural.count - 1) + 1)
        } else {
            order += added
            natural += added
        }
    }

    /// As `insert(_:next:)`, but songs added at the end go before the first of `held` (items,
    /// by index) still to come: what autoplay added stays after what was chosen. Returns the
    /// new items' indices.
    @discardableResult
    public mutating func insert(_ new: [Item], next: Bool, before held: Set<Int>) -> Range<Int> {
        let added = items.count ..< items.count + new.count
        insert(new, next: next)
        if !next, let position, !new.isEmpty,
           let first = order.indices.first(where: { $0 > position && held.contains(order[$0]) }) {
            move(fromPositions: Array(order.count - new.count ..< order.count), toPosition: first)
        }
        return added
    }

    /// Restore an edit without reusing an item index or losing later Autoplay picks.
    mutating func restoreOrder(from snapshot: Self, preserving autoplay: Set<Int>) {
        guard let current = currentIndex, let restored = snapshot.order.firstIndex(of: current) else { return }
        let picks = order.filter { $0 >= snapshot.items.count && autoplay.contains($0) }
        order = snapshot.order + picks
        natural = snapshot.natural + picks
        position = restored
    }

    /// Takes the items (by index) that are still to come out of the queue.
    public mutating func removeUpcoming(_ removing: Set<Int>) {
        guard let position else { return }
        for p in order.indices.reversed() where p > position && removing.contains(order[p]) {
            remove(atPosition: p)
        }
    }

    /// Takes the item at an order position out of the queue. The current item stays.
    public mutating func remove(atPosition p: Int) {
        guard let position, order.indices.contains(p), p != position else { return }
        let item = order.remove(at: p)
        natural.removeAll { $0 == item }
        if p < position { self.position = position - 1 }
    }

    /// Moves the items at order positions `from` (those after the current one) to just before
    /// position `to`, as a dragged list does. Unshuffled, the natural order follows; shuffled,
    /// only this shuffle's order changes.
    public mutating func move(fromPositions from: [Int], toPosition to: Int) {
        guard let position else { return }
        let moving = Set(from.filter { $0 > position && $0 < order.count }).sorted()
        guard !moving.isEmpty else { return }
        let to = min(max(to, position + 1), order.count)
        let moved = moving.map { order[$0] }
        for p in moving.reversed() { order.remove(at: p) }
        order.insert(contentsOf: moved, at: to - moving.filter { $0 < to }.count)
        if !isShuffled { natural = order }
    }

    /// Moves the item at an order position to play right after the current one.
    public mutating func moveToNext(fromPosition p: Int) {
        guard let position, order.indices.contains(p), p != position else { return }
        let item = order[p]
        remove(atPosition: p)
        guard let now = self.position else { return }
        let current = order[now]
        order.insert(item, at: now + 1)
        natural.insert(item, at: (natural.firstIndex(of: current) ?? natural.count - 1) + 1)
    }
}

extension PlayQueue: Codable where Item: Codable {
    private enum CodingKeys: String, CodingKey {
        case items, order, natural, position, isShuffled, repeatMode
    }

    public init(from decoder: any Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        items = try data.decode([Item].self, forKey: .items)
        order = try data.decode([Int].self, forKey: .order)
        natural = try data.decode([Int].self, forKey: .natural)
        position = try data.decodeIfPresent(Int.self, forKey: .position)
        isShuffled = try data.decode(Bool.self, forKey: .isShuffled)
        repeatMode = try data.decode(Repeat.self, forKey: .repeatMode)

        let active = Set(order)
        guard active.count == order.count, active.count == natural.count, active == Set(natural),
              order.allSatisfy(items.indices.contains),
              position.map(order.indices.contains) ?? (order.isEmpty && items.isEmpty),
              isShuffled || order == natural else {
            throw DecodingError.dataCorruptedError(forKey: .order, in: data, debugDescription: "Invalid queue order")
        }
    }

    /// Keeps item indices stable when a security-scoped bookmark resolves to a moved file.
    mutating func replaceItems(_ replacements: [Item]) {
        precondition(replacements.count == items.count)
        items = replacements
    }
}
