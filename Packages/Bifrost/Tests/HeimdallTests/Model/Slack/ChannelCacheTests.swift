import BifrostTestSupport
import Testing

@testable import Heimdall

// The messages held for a channel or a thread, and how each page Slack gives merges into them.
@Suite("Slack channel cache")
struct ChannelCacheTests {
    private func message(_ n: Int, _ text: String = "", replies: Int = 0) -> SlackMessage {
        SlackMessage(
            ts: SlackFixtures.ts(n), user: SlackFixtures.author,
            text: text.isEmpty ? "m\(n)" : text, threadTs: nil, replies: replies,
            edited: !text.isEmpty)
    }

    private func messages(_ range: ClosedRange<Int>) -> [SlackMessage] {
        range.reversed().map { message($0) }
    }

    private func numbers(_ cache: ChannelCache) -> [Int] {
        cache.messages.compactMap { Int($0.ts.dropFirst(7).prefix(3)) }
    }

    // A newer page replaces what it holds (an edit), drops what it doesn't within its span (a
    // deletion), keeps what's older than its span, and says whether anything changed.
    @Test func aNewerPageReplacesEditsAndDropsDeletions() {
        var cache = ChannelCache()
        #expect(cache.merge(messages(1...6), hasMore: true) == (true, false))
        let page = [message(6), message(5, "edited"), message(3)]
        #expect(cache.merge(page, hasMore: true) == (true, false))
        expectEqual(numbers(cache), [6, 5, 3, 2, 1])
        expectEqual(cache.messages[1].text, "edited")
        #expect(cache.merge(page, hasMore: true) == (false, false))
        // A newest page reaches up to now, so a newer message it doesn't hold has gone too.
        #expect(cache.merge([message(5, "edited"), message(3)], hasMore: true) == (true, false))
        expectEqual(numbers(cache), [5, 3, 2, 1])
        // With nothing more, the page is the whole channel.
        #expect(cache.merge([message(3)], hasMore: false) == (true, false))
        expectEqual(numbers(cache), [3])
        #expect(cache.merge([], hasMore: false) == (true, false))
        #expect(cache.isEmpty)
    }

    // A newest page whose oldest message is newer than the newest held leaves a gap, which older
    // pages fill from the top down until one reaches what was held or Slack has nothing older.
    @Test func aGapIsFilledFromTheTopDown() {
        var cache = ChannelCache(messages(1...3))
        #expect(cache.merge(messages(20...22), hasMore: true) == (true, true))
        #expect(cache.mergeOlder(messages(15...19), hasMore: true) == (true, true))
        // The next page reaches below the gap's floor, so it's filled, and a message it doesn't
        // hold in its span (2) has gone.
        let reaching = [message(14), message(5), message(3), message(1)]
        #expect(cache.mergeOlder(reaching, hasMore: true) == (true, false))
        expectEqual(numbers(cache), [22, 21, 20, 19, 18, 17, 16, 15, 14, 5, 3, 1])
        // With no gap, an older page is one a newer read has overtaken, and it's dropped.
        #expect(cache.mergeOlder([message(4)], hasMore: false) == (false, false))
        // A gap that Slack says has nothing older below it drops what was held there.
        var other = ChannelCache([message(1)])
        #expect(other.merge([message(9)], hasMore: true) == (true, true))
        #expect(other.mergeOlder([message(8)], hasMore: false) == (true, false))
        expectEqual(numbers(other), [9, 8])
    }

    // A gap that older pages didn't fill stays through later newest pages, under both one that
    // meets the messages above it and one that leaves another gap, until it's filled.
    @Test func aGapStaysUntilItsFilled() {
        var cache = ChannelCache(messages(1...3))
        _ = cache.merge(messages(20...22), hasMore: true)
        #expect(cache.merge(messages(21...23), hasMore: true) == (true, true))
        expectEqual(cache.olderFrom(0), SlackFixtures.ts(20))
        // What's held between the two gaps is read again with them.
        #expect(cache.merge(messages(30...32), hasMore: true) == (true, true))
        expectEqual(cache.olderFrom(0), SlackFixtures.ts(30))
        #expect(cache.mergeOlder(messages(18...29), hasMore: true) == (true, true))
        #expect(cache.mergeOlder(messages(3...17), hasMore: true) == (true, false))
        expectEqual(numbers(cache), Array((1...32).reversed()))
        // Once the 200 kept are all newer than the gap, there's nothing left to fill it for.
        var trimmed = ChannelCache(messages(1...3))
        _ = trimmed.merge(messages(10...109), hasMore: true)
        _ = trimmed.merge(messages(110...250), hasMore: true)
        #expect(trimmed.hasGap)
        _ = trimmed.mergeOlder(messages(40...109), hasMore: true)
        #expect(!trimmed.hasGap)
    }

    // While fewer messages are held than wanted, older pages go on below the oldest one, joins
    // included, until there are enough or Slack has nothing older.
    @Test func olderPagesMakeUpWhatWasAskedFor() {
        var cache = ChannelCache()
        let stamps = [SlackFixtures.ts(5)]
        #expect(
            cache.merge(messages(6...10), stamps: stamps, hasMore: true, wanted: 7) == (true, true))
        expectEqual(cache.olderFrom(7), SlackFixtures.ts(5))
        #expect(!cache.hasGap)
        #expect(cache.mergeOlder(messages(3...4), hasMore: true, wanted: 7) == (true, false))
        // Another newest page doesn't forget how far back it's read.
        #expect(cache.merge(messages(8...11), hasMore: true, wanted: 7) == (true, false))
        expectEqual(cache.olderFrom(20), SlackFixtures.ts(3))
        #expect(cache.mergeOlder(messages(1...2), hasMore: false, wanted: 20) == (true, false))
        #expect(cache.olderFrom(20) == nil)
    }

    // An empty cache has no gap to fill, however much more Slack has.
    @Test func aFirstPageLeavesNoGap() {
        var cache = ChannelCache()
        #expect(cache.merge([message(9), message(8)], hasMore: true) == (true, false))
    }

    @Test func theNewest200AreKept() {
        var cache = ChannelCache()
        _ = cache.merge(messages(1...250), hasMore: false)
        expectEqual(cache.messages.count, ChannelCache.keep)
        #expect(numbers(cache).first == 250 && numbers(cache).last == 51)
        expectEqual(cache.newest(3).map(\.ts), [250, 249, 248].map(SlackFixtures.ts))
        #expect(cache.newest(0).isEmpty && cache.newest(-1).isEmpty)
    }

    // A thread is read from its parent on: each page replaces its own span, the last reaches up
    // to now, and the parent stays when the replies pass the cap.
    @Test func aThreadKeepsItsParent() {
        var thread = ChannelCache()
        let first = [message(1, replies: 3), message(2), message(3)]
        #expect(thread.mergeReplies(first, hasMore: true, first: true) == (true, true))
        #expect(thread.mergeReplies([message(4)], hasMore: false, first: false) == (true, false))
        expectEqual(numbers(thread), [4, 3, 2, 1])
        // Reading it again from the parent, with a reply gone.
        #expect(
            thread.mergeReplies([message(1, replies: 2), message(3)], hasMore: false, first: true)
                == (true, false))
        expectEqual(numbers(thread), [3, 1])
        var long = ChannelCache()
        _ = long.mergeReplies(messages(1...150), hasMore: true, first: true)
        _ = long.mergeReplies(messages(151...300), hasMore: false, first: false)
        expectEqual(long.messages.count, ChannelCache.keep)
        #expect(numbers(long).first == 300 && numbers(long).last == 1)
        expectEqual(numbers(long).dropLast().last, 102)
    }

    // A long thread's next read goes on after the newest reply reached until it has the end, and
    // then starts a few replies back, so an edit or a deletion there still shows.
    @Test func aThreadsNextReadStartsNearItsEnd() {
        var thread = ChannelCache()
        #expect(thread.repliesStart(again: 2) == nil)
        let first = [message(1, replies: 9)] + messages(2...5)
        _ = thread.mergeReplies(first, hasMore: true, first: true)
        expectEqual(thread.repliesStart(again: 2), SlackFixtures.ts(5))
        _ = thread.mergeReplies(messages(6...10), hasMore: false, first: false)
        expectEqual(thread.repliesStart(again: 2), SlackFixtures.ts(8))
        #expect(thread.repliesStart(again: 9) == nil)
        let last = [message(1, replies: 9), message(10, "edited"), message(11)]
        #expect(
            thread.mergeReplies(last, hasMore: false, first: false, after: SlackFixtures.ts(8))
                == (true, false))
        expectEqual(numbers(thread), [11, 10, 8, 7, 6, 5, 4, 3, 2, 1])
        expectEqual(thread.messages[1].text, "edited")
    }

    // MARK: Task 5 review, Important 1

    // A page's span reaches down to everything on it, a join at its bottom included, so a
    // message deleted just above that join goes.
    @Test func aJoinAtTheBottomOfAPageStillClearsAboveIt() {
        var cache = ChannelCache([message(1), message(2)] + messages(4...10))
        let page = messages(5...12)
        let stamps = [3, 5, 6, 7, 8, 9, 10, 11, 12].map(SlackFixtures.ts)
        #expect(cache.merge(page, stamps: stamps, hasMore: true) == (true, false))
        expectEqual(numbers(cache), [12, 11, 10, 9, 8, 7, 6, 5, 2, 1])
    }

    // A newest page of nothing but joins still clears its span, and opens a gap above what's
    // held, which the older pages then fill, a deletion in it included.
    @Test func aNewestPageOfOnlyJoinsClearsItsSpanAndOpensAGap() {
        var cache = ChannelCache(messages(1...10) + [message(20)])
        let joins = (11...19).map(SlackFixtures.ts) + (21...26).map(SlackFixtures.ts)
        #expect(cache.merge([], stamps: joins, hasMore: true) == (true, false))
        expectEqual(numbers(cache), Array((1...10).reversed()))

        var held = ChannelCache(messages(1...10))
        let later = (11...25).map(SlackFixtures.ts)
        #expect(held.merge([], stamps: later, hasMore: true) == (false, true))
        let older = messages(1...9)
        let stamps = (1...9).map(SlackFixtures.ts)
        #expect(held.mergeOlder(older, stamps: stamps, hasMore: true) == (true, false))
        expectEqual(numbers(held), Array((1...9).reversed()))
    }

    // A thread read again in three pages loses a reply deleted at the seam between two of them,
    // as each later page reaches down to just above the last page's newest.
    @Test func aReplyDeletedAtAPageSeamGoes() {
        var thread = ChannelCache()
        let whole = [message(1, replies: 9)] + messages(2...10).reversed()
        _ = thread.mergeReplies(whole, hasMore: false, first: true)
        expectEqual(numbers(thread), Array((1...10).reversed()))
        let first = [message(1, replies: 8), message(2), message(3), message(4)]
        #expect(thread.mergeReplies(first, hasMore: true, first: true) == (true, true))
        #expect(thread.mergeReplies(messages(6...8), hasMore: true, first: false) == (true, true))
        expectEqual(numbers(thread), [10, 9, 8, 7, 6, 4, 3, 2, 1])
        #expect(thread.mergeReplies(messages(9...9), hasMore: false, first: false) == (true, false))
        expectEqual(numbers(thread), [9, 8, 7, 6, 4, 3, 2, 1])
    }

    // Slack may give the parent again at the top of each later page, which doesn't make that
    // page reach back over the replies the first page brought.
    @Test func aLaterPageThatStartsWithTheParentKeepsTheFirstPagesReplies() {
        var thread = ChannelCache()
        let first = [message(1, replies: 4), message(2), message(3)]
        #expect(thread.mergeReplies(first, hasMore: true, first: true) == (true, true))
        let later = [message(1, replies: 4), message(4), message(5)]
        #expect(thread.mergeReplies(later, hasMore: false, first: false) == (true, false))
        expectEqual(numbers(thread), [5, 4, 3, 2, 1])
        // A last page that holds only the parent says every reply after the last page has gone.
        let again = [message(1, replies: 2), message(2), message(3)]
        #expect(thread.mergeReplies(again, hasMore: true, first: true) == (true, true))
        let onlyParent = [message(1, replies: 2)]
        #expect(thread.mergeReplies(onlyParent, hasMore: false, first: false) == (true, false))
        expectEqual(numbers(thread), [3, 2, 1])
    }
}
