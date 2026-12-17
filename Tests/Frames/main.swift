import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "PASS " : "FAIL ") + what); if !ok { failures += 1 } }

final class Seen: @unchecked Sendable {
    private let l = NSLock(); private var v: [Int] = []
    func add(_ i: Int) { l.lock(); v.append(i); l.unlock() }
    var all: [Int] { l.lock(); defer { l.unlock() }; return v }
}

// 60 fps in, 30 ms of effects per frame (like the background blur): 3 seconds.
let seen = Seen()
let slow = LatestFrame<Int>(label: "slow") { i in usleep(30_000); seen.add(i) }
var worst = 0.0
for i in 0..<180 {
    let t = DispatchTime.now().uptimeNanoseconds
    slow.offer(i)
    worst = max(worst, Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
    usleep(16_667)
}
usleep(150_000)
let s = seen.all
let gap = zip(s, s.dropFirst()).map { $1 - $0 }.max() ?? 999
check(worst < 10, "delivering does not block the decoder (\(String(format: "%.2f", worst)) ms)")
check(zip(s, s.dropFirst()).allSatisfy { $0 < $1 }, "in order, no repeats")
check(gap <= 5, "no big jumps: at most \(gap - 1) frames skipped in a row")
check(s.count > 60, "keeps showing (\(s.count) of 180)")
check(s.last == 179, "the last one is always shown")

// Fast enough: nothing is skipped.
let all = Seen()
let fast = LatestFrame<Int>(label: "fast") { all.add($0) }
for i in 0..<60 { fast.offer(i); usleep(10_000) }
usleep(50_000)
check(all.all == Array(0..<60), "if the Mac is fast enough, none is skipped")

// The stream ends: the waiting frame is not drawn.
let end = Seen()
let e = LatestFrame<Int>(label: "end") { usleep(50_000); end.add($0) }
e.offer(1); usleep(10_000); e.offer(2); e.clear(); usleep(150_000)
check(end.all == [1], "when the stream ends the waiting frame is not drawn")
e.offer(3); usleep(100_000)
check(end.all == [1, 3], "and it works again after reconnecting")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
