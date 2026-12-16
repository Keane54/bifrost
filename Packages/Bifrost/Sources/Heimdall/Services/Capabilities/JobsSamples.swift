import BifrostModuleHostCore

// A sample mode run's answer to jobs.json's call: a job answers at once with the file's text for a
// text job and its JSON for a JSON one, as each wants its own, or no-sample-data when the file has
// no answer of that kind. Nothing reaches the CLI.
@MainActor
package final class JobsSamples: JobsCalls {
    private let text: String?
    private let json: WireValue?

    // json is nil when the file gives none, and .null when it gives null, which is an answer, as
    // a real JSON job's can be. Nonisolated, so a sample run's services, which aren't made on the
    // main actor, can make it.
    package nonisolated init(text: String?, json: WireValue?) {
        self.text = text
        self.json = json
    }

    package func job(
        prompt: String, input: String, json asked: Bool, for module: CallingModule
    ) async -> Result<JobAnswer, CallRefusal> {
        if asked {
            guard let json else { return .failure(.noSampleData) }
            return .success(.jobJSON(JobJSON(json: json)))
        }
        guard let text else { return .failure(.noSampleData) }
        return .success(.jobText(JobText(text: text)))
    }
}
