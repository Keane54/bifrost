import BifrostReviews
import BifrostTestSupport

// The log of the Reviews watcher in a test.
extension Recorder: ReviewsLog where Value == ReviewsLogEvent {}
