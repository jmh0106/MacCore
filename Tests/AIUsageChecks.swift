import Foundation

@main enum AIUsageChecks {
    static func main() {
        var codex = UsageReading<Int>()
        var antigravity = UsageReading<Int>()
        let initial = Date(timeIntervalSince1970: 1_800_000_000)
        codex.failed("offline")
        assert(codex.failure != nil && !codex.isStale && codex.value == nil && codex.updatedAt == nil)
        codex.received(78, at: initial)
        antigravity.received(90, at: initial)
        codex.failed("timeout")
        assert(codex.value == 78 && codex.updatedAt == initial && codex.isStale)
        assert(!antigravity.isStale && antigravity.value == 90)
        let retry = initial.addingTimeInterval(300)
        codex.received(62, at: retry)
        assert(!codex.isStale && codex.failure == nil && codex.value == 62 && codex.updatedAt == retry)
        print("PASS: initial error, stale result and successful retry")
    }
}
