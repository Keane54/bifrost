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
// cache keeps that gap, over later newest pages too, until older pages have filled it
// (mergeOlder). Older pages also go on below the oldest message held while there are fewer than a
// module asked for. A thread is read from its parent on, a page at a time with the cursor
// (mergeReplies), each page reaching from just above the last one's newest, so the pages meet, and
// its parent stays when the replies pass `keep`.
package struct ChannelCache: Sendable {
    // The most messages a channel or thread keeps.
    package static let keep = 200

    package private(set) var messages: [SlackMessage] = []
    // The span newest pages have left unread: above the newest message held before them, and below
    // the oldest they brought or the oldest an older page has brought since. Messages held between
    // two such pages are inside it and get read again, so there's only ever one.
    private var gap: Gap?
    // The oldest ts read so far, which messages further back come before, or nil when Slack has
    // none.
    private var bottom: String?
    // A thread's parent, which the first page of its replies starts with, and the newest ts the
    // last page of its replies reached, where the next page's span starts.
    private var parent: String?
    private var repliesReached: String?
    // True once Slack has given the thread's last page.
    private var repliesEnded = false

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

    // True while messages between two that are held were never read.
    package var hasGap: Bool { gap != nil }

    // The ts that the next older page comes before: the top of the gap, or the oldest ts read when
    // fewer than wanted are held. nil when there's nothing older to read.
    package func olderFrom(_ wanted: Int) -> String? {
        gap?.ceiling ?? (messages.count < wanted ? bottom : nil)
    }

    // A channel's newest page, with the ts of everything on it (stamps), which a test can leave
    // out when the page holds nothing left out, and how many messages the modules want.
    // needsOlderPage says older pages have something to fill (olderFrom, mergeOlder). An empty page
    // with nothing more means the channel has no messages left at all.
    package mutating func merge(
        _ page: [SlackMessage], stamps: [String] = [], hasMore: Bool, wanted: Int = 0
    ) -> (changed: Bool, needsOlderPage: Bool) {
        let page = Self.ordered(page)
        let before = messages.first?.ts
        guard let oldest = (stamps + page.map(\.ts)).min() else {
            if hasMore { return (false, false) }
            (gap, bottom) = (nil, nil)
            return (replace(with: [], in: { _ in true }), false)
        }
        let changed = replace(with: page, in: { !hasMore || $0 >= oldest })
        if !hasMore {
            (gap, bottom) = (nil, nil)
        } else if let before, oldest > (gap?.floor ?? before) {
            // A page that meets what's above an earlier gap leaves that gap as it was.
            let ceiling = oldest > before ? oldest : min(gap?.ceiling ?? oldest, oldest)
            gap = Gap(floor: gap?.floor ?? before, ceiling: ceiling)
        } else {
            gap = nil
            if before == nil || bottom.map({ oldest < $0 }) == true { bottom = oldest }
        }
        settle()
        return (changed, olderFrom(wanted) != nil)
    }

    // An older page, which reaches down from olderFrom. It's dropped when there's nothing older to
    // read, as a newer page has come since. A gap is filled once a page reaches the newest message
    // held before it, or Slack has nothing older.
    package mutating func mergeOlder(
        _ page: [SlackMessage], stamps: [String] = [], hasMore: Bool, wanted: Int = 0
    ) -> (changed: Bool, needsOlderPage: Bool) {
        guard let from = olderFrom(wanted) else { return (false, false) }
        let page = Self.ordered(page.filter { $0.ts < from })
        let reach = (stamps + page.map(\.ts)).filter { $0 < from }
        guard let oldest = reach.min() else {
            // An empty page says nothing about the span, unless Slack has nothing older, when
            // everything below has gone.
            if hasMore { return (false, true) }
            (gap, bottom) = (nil, nil)
            return (replace(with: [], in: { $0 < from }), false)
        }
        let changed = replace(with: page, in: { $0 < from && (!hasMore || $0 >= oldest) })
        if !hasMore {
            (gap, bottom) = (nil, nil)
        } else if let floor = gap?.floor, oldest > floor {
            gap?.ceiling = oldest
        } else {
            gap = nil
            if let reached = bottom { bottom = min(reached, oldest) }
        }
        settle()
        return (changed, olderFrom(wanted) != nil)
    }

    // Puts the marks right once a page has gone in. Messages past `keep` have left the old end, so
    // what's further back starts at the oldest one kept, and a gap with nothing held below it is
    // only what's further back.
    private mutating func settle() {
        let last = messages.last?.ts
        if messages.count == Self.keep, let last { bottom = max(bottom ?? last, last) }
        if let gap, last.map({ $0 >= gap.ceiling }) ?? true {
            bottom = gap.ceiling
            self.gap = nil
        }
    }

    // A page of a thread, read from its parent on, with the ts of everything on it (stamps). The
    // first page's span runs from the parent to its newest, and each later one's from just above
    // the newest the page before reached, so a reply deleted at the seam between two pages goes
    // too. The parent never counts towards a later page's reach, as Slack may give it again at
    // the top of each page. The last page, with nothing more, reaches up to now. after is where the
    // page starts when it's the first of a read that goes on from there (repliesStart).
    // needsNextPage says Slack has more.
    package mutating func mergeReplies(
        _ page: [SlackMessage], stamps: [String] = [], hasMore: Bool, first: Bool,
        after: String? = nil
    ) -> (changed: Bool, needsNextPage: Bool) {
        let page = Self.ordered(page)
        let all = stamps + page.map(\.ts)
        if first {
            parent = all.min()
            repliesReached = nil
        }
        if let after { repliesReached = after }
        repliesEnded = !hasMore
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

    // Where the next read of a long thread starts, so it doesn't begin at the parent each time:
    // after the newest reply reached when the last read didn't get to the end, and otherwise
    // before the newest `again` replies, whose edits and deletions show then. nil starts at the
    // parent.
    package func repliesStart(again: Int) -> String? {
        guard repliesEnded else { return repliesReached }
        let replies = messages.filter { $0.ts != parent }
        return replies.indices.contains(again) ? replies[again].ts : nil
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
