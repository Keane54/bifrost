// The messages Bifrost holds in memory for one channel or one thread, newest first, at most the
// newest `keep`. Each read from Slack covers a span of time, and everything in that span is as
// Slack has it now: a message on the page replaces the one held (so an edit shows), one held in
// the span that the page doesn't have has gone (so a deletion shows), and anything outside the
// span stays as it was.
//
// A page's span comes from everything on it, the joins and other left-out messages included
// (stamps), so a deletion just above a join at a page's edge still shows, and a page of nothing
// but joins still clears its span. A channel's newest page reaches up to now, so its span is
// everything from its oldest on, or the whole channel when Slack has nothing more. When that
// oldest is newer than the newest message held, the messages between were never read, and the
// cache keeps that gap so the reader can fill it with older pages (mergeOlder). A thread is read
// from its parent on, a page at a time with the cursor (mergeReplies), each page reaching from
// just above the last one's newest, so the pages meet, and its parent stays when the replies pass
// `keep`.
package struct ChannelCache: Sendable {
    // The most messages a channel or thread keeps.
    package static let keep = 200

    package private(set) var messages: [SlackMessage] = []
    // The span the last newest page left unread: above the newest message held before it, and
    // below the oldest it brought or the oldest an older page has brought since.
    private var gap: Gap?
    // A thread's parent, which the first page of its replies starts with, and the newest ts the
    // last page of its replies reached, where the next page's span starts.
    private var parent: String?
    private var repliesReached: String?

    private struct Gap: Sendable {
        let floor: String
        var ceiling: String
    }

    package init(_ messages: [SlackMessage] = []) {
        self.messages = Self.ordered(messages)
    }

    package var isEmpty: Bool { messages.isEmpty }

    // The newest limit messages, newest first.
    package func newest(_ limit: Int) -> [SlackMessage] {
        Array(messages.prefix(max(0, limit)))
    }

    // A channel's newest page, with the ts of everything on it (stamps), which a test can leave
    // out when the page holds nothing left out. needsOlderPage says the page left a gap above what
    // was held, which older pages read with the page's cursor fill (mergeOlder). An empty page
    // with nothing more means the channel has no messages left at all.
    package mutating func merge(_ page: [SlackMessage], stamps: [String] = [], hasMore: Bool)
        -> (changed: Bool, needsOlderPage: Bool)
    {
        let page = Self.ordered(page)
        let before = messages.first?.ts
        gap = nil
        guard let oldest = (stamps + page.map(\.ts)).min() else {
            return (hasMore ? false : replace(with: [], in: { _ in true }), false)
        }
        let changed = replace(with: page, in: { !hasMore || $0 >= oldest })
        if let before, hasMore, oldest > before { gap = Gap(floor: before, ceiling: oldest) }
        return (changed, gap != nil)
    }

    // An older page read with the cursor, which fills the gap the newest page left, from below
    // the gap's top. It's dropped when there's no gap, as a newer page has come since. The gap is
    // filled once a page reaches the newest message held before it, or Slack has nothing older.
    package mutating func mergeOlder(_ page: [SlackMessage], stamps: [String] = [], hasMore: Bool)
        -> (changed: Bool, needsOlderPage: Bool)
    {
        guard let current = gap else { return (false, false) }
        let page = Self.ordered(page.filter { $0.ts < current.ceiling })
        let reach = (stamps + page.map(\.ts)).filter { $0 < current.ceiling }
        guard let oldest = reach.min() else {
            // An empty page says nothing about the span, unless Slack has nothing older, when
            // everything below the gap's top has gone.
            if hasMore { return (false, true) }
            gap = nil
            return (replace(with: [], in: { $0 < current.ceiling }), false)
        }
        let changed = replace(
            with: page, in: { $0 < current.ceiling && (!hasMore || $0 >= oldest) })
        if hasMore && oldest > current.floor {
            gap?.ceiling = oldest
        } else {
            gap = nil
        }
        return (changed, gap != nil)
    }

    // A page of a thread, read from its parent on, with the ts of everything on it (stamps). The
    // first page's span runs from the parent to its newest, and each later one's from just above
    // the newest the page before reached, so a reply deleted at the seam between two pages goes
    // too. The parent never counts towards a later page's reach, as Slack may give it again at
    // the top of each page. The last page, with nothing more, reaches up to now. needsNextPage
    // says Slack has more.
    package mutating func mergeReplies(
        _ page: [SlackMessage], stamps: [String] = [], hasMore: Bool, first: Bool
    ) -> (changed: Bool, needsNextPage: Bool) {
        let page = Self.ordered(page)
        let all = stamps + page.map(\.ts)
        if first {
            parent = all.min()
            repliesReached = nil
        }
        let reach = first ? all : all.filter { $0 != self.parent }
        let newest = reach.max()
        // A page with nothing on it says nothing about the thread while Slack has more.
        if hasMore && newest == nil { return (false, true) }
        let starts: (String) -> Bool
        if first {
            starts = { _ in true }
        } else if let reached = repliesReached {
            starts = { $0 > reached }
        } else if let oldest = reach.min() {
            // A later page with no page before it, which only a thread forgotten meanwhile has.
            starts = { $0 >= oldest }
        } else {
            return (false, hasMore)
        }
        // A later page's span leaves the parent out, wherever Slack puts it.
        let leftOut = first ? nil : parent
        let changed = replace(with: page) { ts in
            ts != leftOut && starts(ts) && (!hasMore || newest.map { ts <= $0 } == true)
        }
        if let newest { repliesReached = newest }
        return (changed, hasMore)
    }

    // Takes out every held message in the span, puts the page in, and keeps the newest `keep`,
    // or a thread's parent and the newest replies.
    private mutating func replace(with page: [SlackMessage], in span: (String) -> Bool) -> Bool {
        let merged = Self.ordered(page + messages.filter { !span($0.ts) })
        var kept = Array(merged.prefix(Self.keep))
        if merged.count > Self.keep, let parent, !kept.contains(where: { $0.ts == parent }),
            let message = merged.first(where: { $0.ts == parent })
        {
            kept[kept.count - 1] = message
        }
        let changed = kept != messages
        messages = kept
        return changed
    }

    // Newest first, with one message for each ts, the first one given.
    private static func ordered(_ messages: [SlackMessage]) -> [SlackMessage] {
        var seen = Set<String>()
        return messages.filter { seen.insert($0.ts).inserted }.sorted { $0.ts > $1.ts }
    }
}
