# Wave 0 · Secure and Measure the Baseline — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every device log names its build, and it measures start, home, detail, picture hosts and memory, so that waves 2–5 have a before/after number and a way back.

**Architecture:** Pure formatting and counting lives in `Packages/PlayerCore` (tested on Linux). The app target only reads system values and calls those types. No behaviour of the app changes: this wave only adds log lines, two tools and two documents.

**Tech Stack:** Swift 6.2, Swift Testing, SwiftUI (tvOS), Python 3 (standard library only), Node 22 (standard library only).

**Spec:** audit of 2026-12-05, kept outside the repository: `<workspace>/audit/2026-12-05/15-master-roadmap.md` (wave 0), findings INV-02/03 (`01-repository-inventory.md`), PERF-01/02 (`04-performance.md`), IMG-06 (`05-image-pipeline.md`), DET-05 (`06-networking-detail.md`), TEST-02 (`12-test-strategy.md`), OPS-05 (`13-devops-release.md`).

## Global Constraints

- Branch `audit-w0`, worktree `<workspace>/wt/w0`, based on `5698855`. No push, no merge, no tag, no GitHub setting.
- No behaviour change: no setting, screen, request or timing of the app changes. Only new log lines.
- Everything in the repository is English (comments, docs, commit messages). Log text and UI text stay German, like the existing lines.
- The repository is public: no private address, host name of the user, account, device name or personal name in any file. Addresses come from environment variables.
- Log lines: paths and queries of addresses are never logged, host names are allowed. Every new line must survive `LogRedact.text` unchanged (asserted in tests).
- Nothing under `/tmp`. Scratch files go to `~/.cache/claude-tmp/arbeit/w0/`.
- Core tests (serial, one at a time):
  `cd Packages/PlayerCore && flock ~/.cache/claude-tmp/podman.lock podman run --rm --cpus=2 -v "$PWD":/pkg:Z -w /pkg docker.io/library/swift:6.2 swift test --filter <TestName>`
- The app target cannot be compiled locally (no Mac). App changes are kept small and are compiled by CI after the push is approved. Read the neighbouring code before editing and keep its isolation (`@MainActor`, locks) as it is.
- Each task adds its user-visible line under `## [Unreleased]` in `CHANGELOG.md`.
- Commit after each task. Commit message in English, prefix `Wave 0 T<n>:`.

## Review Focus

1. Many picture hosts in one window (every addon may bring its own): the log must stay short. Expected: at most 6 host lines, the rest summed as `andere`. → Task 3.
2. One sample or none for a host: median and p95 must not crash or print nonsense. → Task 3.
3. The system gives no memory value: the line says `RAM ?` or `frei unbekannt` instead of 0 MB. → Task 4.
4. Detail page left before it is usable: the forced line shows `Bedienbar –`, and no `detail.ready` is logged. → Task 2.
5. `log_stats.py` reads logs from before this wave and logs with broken bytes: no crash, missing sections are simply left out. → Task 5.

---

### Task 1: Build identity and start/home measuring points

**Files:**
- Modify: `Packages/PlayerCore/Sources/PlayerCore/Logging/Metric.swift`
- Modify: `Packages/PlayerCore/Tests/PlayerCoreTests/MetricTests.swift`
- Modify: `App/Sources/AppModel.swift` (`init`, start line near line 150)
- Modify: `App/Sources/RemoteLog.swift` (section „Messpunkte“)
- Modify: `App/Sources/PlayerApp.swift` (`RootView.body`, `ProfilePickerView` callback)
- Create: `App/Sources/ProcessStart.swift`

**Interfaces:**
- Consumes: `AppBuildInfo(info:)`, `AppBuildInfo.buildLabel` (`PlayerCore/Update/AppUpdate.swift`), `RemoteLog.metric`, `RemoteLog.launch`.
- Produces: `Metric.startProcess = "start.process"`, `Metric.startProfilePicked = "start.profilePicked"`, `Metric.homeUsable = "home.usable"`, `Metric.detailReady = "detail.ready"` (appended after `syncNuvio` in this order). `enum ProcessStart { static func date() -> Date? }`. `RemoteLog.profilePicked()`.

- [ ] **Step 1: Extend the test `metricNamesAreUniqueAndFixed`** in `MetricTests.swift`: the expected list ends with `"sync.nuvio", "start.process", "start.profilePicked", "home.usable", "detail.ready"`. Add to `metricLineFormat`:

```swift
#expect(Metric.line(.homeUsable, ms: 640, fields: ["weg": "hero", "ab": "profilwahl"])
        == "home.usable 640 · weg hero · ab profilwahl")
```

- [ ] **Step 2: Run** `swift test --filter MetricTests` (command in Global Constraints). Expected: compile error, the cases do not exist.
- [ ] **Step 3: Add the four cases** to `Metric` with one doc comment each: `start.process` = kernel process start until `AppModel.init`; `start.profilePicked` = launch origin until the profile was chosen; `home.usable` = profile choice (field `ab profilwahl`) or launch origin (field `ab start`) until the home page is usable, field `weg` as in `start.usable`; `detail.ready` = detail page appeared until loading ended and „Abspielen“ can be pressed.
- [ ] **Step 4: Run** `swift test --filter MetricTests`. Expected: PASS.
- [ ] **Step 5: Start line.** In `AppModel.init` replace the version read by `let build = AppBuildInfo(info: Bundle.main.infoDictionary)` and log `"App \(build.version) (\(build.buildLabel)) · …"`; the rest of the line stays byte for byte. Result on the device: `start: App 0.4.0 (342 · audit-w0 · abc1234) · 2 Profil(e) · …`.
- [ ] **Step 6: `ProcessStart.date()`** in the new file: `sysctl` with `[CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]` into `kinfo_proc`, return `kp_proc.p_starttime` as `Date`; `nil` when the call fails or the time is 0. In `AppModel.init`, directly after `RemoteLog.launch = …`: when a date comes back and lies 0…60 s in the past, `RemoteLog.metric(.startProcess, ms: …, once: true)`; otherwise log nothing.
- [ ] **Step 7: Profile choice and home.** In `RemoteLog`: `private static var pickedAt: ContinuousClock.Instant?`; `static func profilePicked()` sets it once and logs `start.profilePicked` (ms since `launch`, `once: true`). Call it in `RootView` inside the `ProfilePickerView { … }` callback before `pickedProfile = true`. In `RemoteLog.startUsable(_:at:)`: for every `way` other than `"profilwahl"` and `"wiederherstellung"` also log `home.usable` once, ms from `pickedAt ?? launch` to `at`, fields `["weg": way, "ab": pickedAt == nil ? "start" : "profilwahl"]`. `start.usable` itself stays unchanged.
- [ ] **Step 8: CHANGELOG line and commit.**

---

### Task 2: Detail page — „Bewertung“, „Bedienbar“, `detail.ready`

**Files:**
- Modify: `Packages/PlayerCore/Sources/PlayerCore/Models/DetailLoad.swift`
- Modify: `Packages/PlayerCore/Tests/PlayerCoreTests/DetailLoadTests.swift`
- Modify: `App/Sources/Views/Detail/DetailView.swift` (load task near lines 150–200, `markLoad` near 340)

**Interfaces:**
- Consumes: `Metric.detailReady` (Task 1).
- Produces: `DetailLoadTimeline.Part.ratings = "Bewertung"`, `.usable = "Bedienbar"`, declared after `.tech`.

- [ ] **Step 1: Tests.** Update the three existing expectations (the line now ends with the two new parts) and add:

```swift
@Test func detailTimelineWaitsForUsable() {
    var t = DetailLoadTimeline(title: "Serie", expectsTech: false)
    t.mark(.id, ms: 0); t.mark(.tmdb, ms: 300); t.mark(.meta, ms: 800)
    #expect(t.takeLine() == nil)                       // not usable yet
    t.mark(.ratings, ms: 900); t.mark(.usable, ms: 950)
    #expect(t.takeLine() == "Ladezeiten Serie · ID 0 ms · TMDB 300 ms · Meta 800 ms · Poster – · Bewertung 900 ms · Bedienbar 950 ms")
}

@Test func detailTimelineLeftBeforeUsable() {
    var t = DetailLoadTimeline(title: "Film", expectsTech: true)
    t.mark(.id, ms: 10)
    #expect(t.takeLine(force: true) == "Ladezeiten Film · ID 10 ms · TMDB – · Meta – · Poster – · Technik – · Bewertung – · Bedienbar –")
}
```

- [ ] **Step 2: Run** `swift test --filter DetailLoadTests`. Expected: FAIL (unknown members).
- [ ] **Step 3: Implement.** Add the two parts; `required` gains `.usable` in both variants (`.ratings` stays optional, like `.poster`); `line` prints all parts in declaration order, `.tech` only with `expectsTech`.
- [ ] **Step 4: Run** `swift test --filter DetailLoadTests`. Expected: PASS.
- [ ] **Step 5: Wire `DetailView`.** `markLoad(.ratings)` directly after each `ratings = await …` assignment of the load task. Where the task sets `loading = false`: `markLoad(.usable)` and, when `appeared` is set, `RemoteLog.metric(.detailReady, ms: <ms since appeared>, fields: ["art": isSeries ? "serie" : "film"])`. A cancelled task (page left) logs neither.
- [ ] **Step 6: CHANGELOG line and commit.**

---

### Task 3: Network time per picture host

**Files:**
- Create: `Packages/PlayerCore/Sources/PlayerCore/Logging/ImageHostTally.swift`
- Create: `Packages/PlayerCore/Tests/PlayerCoreTests/ImageHostTallyTests.swift`
- Modify: `App/Sources/ImagePipeline.swift` (`ImageLoadMetrics` near line 526, `CacheStats` near line 815)

**Interfaces:**
- Produces:

```swift
public struct ImageHostTally: Sendable, Equatable {
    public static let maxHostLines = 6
    public static let maxSamplesPerHost = 500
    public init()
    public var isEmpty: Bool { get }
    /// One finished network download. `proto`: URLSession's protocol name ("h2", "h3", "http/1.1"), nil = unknown.
    public mutating func network(host: String, ms: Int, bytes: Int, reused: Bool, proto: String?)
    /// One download answered from the URLCache.
    public mutating func local(host: String)
    /// One line per host, most network downloads first; hosts beyond `maxHostLines` are summed under the name `andere`.
    public func lines() -> [String]
}
```

Line format (category `bilder`):
`Netz image.tmdb.org 14 · Median 182 ms · p95 640 ms · wiederverwendet 93 % · h2 12 · h3 2 · 1,4 MB · lokal 3`
- Percentile: nearest rank on the sorted values, `sorted[max(0, Int((p * Double(n)).rounded(.up)) - 1)]`.
- Protocol labels: `h2`, `h3`, `http/1.1` → `h1`, anything else or nil → `?`; printed in the order h1, h2, h3, ?, only those that occurred.
- MB with one decimal and comma, like `PictureArrivalStats.mb`. `· lokal n` only when n > 0. A host with local answers only: `Netz <host> 0 · lokal 3`.
- An empty host name is counted as `unbekannt`. Samples beyond `maxSamplesPerHost` still count in n and bytes but not in the percentiles.

- [ ] **Step 1: Tests** in the new file, at least: `hostLineFormat` (the example line above, built from 14 samples), `singleSample` (n = 1: median = p95 = the value), `localOnly`, `capsHosts` (8 hosts → 6 lines + one `Netz andere …` line that sums the two smallest), `emptyTallyHasNoLines`, `survivesRedaction` (`LogRedact.text(line) == line` for hosts `image.tmdb.org` and `example.invalid`). If `LogRedact` changes a bare host name, stop and report instead of changing `LogRedact`.
- [ ] **Step 2: Run** `swift test --filter ImageHostTallyTests`. Expected: FAIL (type missing).
- [ ] **Step 3: Implement `ImageHostTally`.**
- [ ] **Step 4: Run** `swift test --filter ImageHostTallyTests`. Expected: PASS.
- [ ] **Step 5: Wire the app.** `ImageLoadMetrics.urlSession(_:task:didFinishCollecting:)` reads from the last transaction: host = `request.url?.host`, ms = `fetchStartDate` → `responseEndDate` (skip the sample when either is nil), `countOfResponseBodyBytesReceived`, `isReusedConnection`, `networkProtocolName`; calls `stats.loaded(local:)` as today plus the new `stats.host(…)` / `stats.hostLocal(…)`. `CacheStats` holds an `ImageHostTally` under its existing lock; when `record` emits the 30 s cache line it also emits `hosts.lines()` as separate `bilder` lines and resets the tally. No other code path changes.
- [ ] **Step 6: CHANGELOG line and commit.**

---

### Task 4: Memory line

**Files:**
- Create: `Packages/PlayerCore/Sources/PlayerCore/Logging/MemoryLine.swift`
- Create: `Packages/PlayerCore/Tests/PlayerCoreTests/MemoryLineTests.swift`
- Modify: `App/Sources/RemoteLog.swift` (`init`: timer, memory-warning and background observers)

**Interfaces:**
- Consumes: `ImagePipeline.footprint() -> UInt64?` (nonisolated static, exists), `os_proc_available_memory()`.
- Produces:

```swift
public enum MemoryLine {
    public static let category = "speicher"
    public static let interval: TimeInterval = 60
    /// "RAM 312 MB · frei 1780 MB · Spitze 340 MB"; `reason` appended as " (Speicherwarnung)".
    public static func text(footprintBytes: UInt64?, availableBytes: UInt64, peakBytes: UInt64?, reason: String? = nil) -> String
}
```

- [ ] **Step 1: Tests:** normal line (`312 MB`, `1780 MB`, `340 MB` from byte values, 1 MB = 1 048 576 bytes, rounded down); `footprintBytes: nil` → `RAM ?`; `availableBytes: 0` → `frei unbekannt`; `peakBytes: nil` → no `Spitze` part; with reason; `LogRedact.text(line) == line`.
- [ ] **Step 2: Run** `swift test --filter MemoryLineTests`. Expected: FAIL.
- [ ] **Step 3: Implement `MemoryLine`.**
- [ ] **Step 4: Run** `swift test --filter MemoryLineTests`. Expected: PASS.
- [ ] **Step 5: Wire `RemoteLog`.** A private `logMemory(reason:)` reads both values, keeps the highest footprint of the process in a private var and logs `RemoteLog.info(MemoryLine.category, …)`. Called by a repeating timer every `MemoryLine.interval`, in the existing memory-warning observer (reason `Speicherwarnung`, in addition to the existing `app: Speicherwarnung` line) and in the existing background observer before `flush()` (reason `Hintergrund`).
- [ ] **Step 6: CHANGELOG line and commit.**

---

### Task 5: `tools/log_stats.py`

**Files:**
- Create: `tools/log_stats.py`
- Create: `tools/tests/test_log_stats.py`
- Create: `tools/tests/fixtures/sample.log` (synthetic lines only: invented titles, hosts `image.tmdb.org` and `example.invalid`)
- Source to port: `<workspace>/audit/2026-12-05/werkzeuge/log-stats.py` (outside the repo; hard-coded private paths and day groups must not be carried over).

**Interfaces:**
- `parse(lines: list[str]) -> dict`, `report(stats: dict) -> str`, `main(argv: list[str]) -> int`.
- Usage: `python3 tools/log_stats.py <log file>…` prints one block per file and, with more than one file, a block `gesamt`. Exit 2 without arguments or when a file is missing.
- Keeps every section of the source script (metrics, picture arrival, cache line, frames, backdrop rest, tile swaps, overlays, hangs) and adds: `builds` (distinct build labels from `start: App <version> (<label>)`; a start line without parentheses counts as `unbekannt`), every `metric:` name automatically (n, median, p95, max), `hosts` (per host: sum of n, n-weighted mean of the medians, highest p95, reuse share, local count), `memory` (first, last, highest `RAM`, highest `Spitze`, number of `Speicherwarnung` lines).
- Files are read with `errors="replace"`.

- [ ] **Step 1: Fixture and tests** (`unittest`): the fixture holds two starts (one old line without build, one with `(342 · audit-w0 · abc1234)`), `start.process`, `start.profilePicked`, `home.usable`, `detail.ready` ×3, two windows of `Netz` lines for two hosts, three `speicher: RAM` lines (one with `(Speicherwarnung)`), one `Ladezeiten` line in the new format. Assert the parsed numbers exactly. Further tests: a log with none of the new lines gives a report without the sections `hosts` and `memory` and does not raise; a line with invalid UTF-8 bytes does not raise; `main([])` returns 2.
- [ ] **Step 2: Run** `python3 -I -m unittest discover -s tools/tests -v`. Expected: FAIL (module missing).
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the tests. Expected: PASS. Then run the script on `<workspace>/logs/player-2026-12-05.log` and check that it finishes and reports `builds: unbekannt` (do not paste titles from that log into the repo or the report).
- [ ] **Step 5: Commit.**

---

### Task 6: Install tool, rollback procedure, acceptance record

**Files:**
- Create: `tools/atv_install.mjs` (port of `<workspace>/spike/tools/atv_install.mjs`)
- Create: `tools/tests/atv_install_check.sh`
- Create: `docs/rollback.md`
- Create: `docs/acceptance/2026-12-05-build-5698855.md`
- Modify: `README.md` (one line that links both documents)

**Interfaces:**
- `ATV_BASE=<atvloadly address> [APP_ID=<n>] [WAIT_MIN=<n>] node tools/atv_install.mjs <ipa> [display name]`; default display name `Player`. `ATV_BASE` has no default: exit 2 with a message when it is missing.
- `node tools/atv_install.mjs --check <ipa>`: no network; prints the SHA-256 of the file; when a file `SHA256SUMS` lies beside the IPA and lists its base name, compares and exits 4 on a mismatch; exit 2 when the IPA is missing; exit 0 otherwise.
- The install path runs the same check first, and after `Installation Succeeded` appends `<ISO time>\t<base name>\t<sha256>` to `INSTALLED.log` beside the IPA.
- Messages and comments in English. Upload, device search, entry lookup and WebSocket protocol stay as in the source.

- [ ] **Step 1: `atv_install_check.sh`:** in a fresh directory under `~/.cache/claude-tmp/arbeit/w0/`, with a small dummy file as IPA: `--check` without `SHA256SUMS` → exit 0 and prints the hash; with a matching entry → 0; with a wrong entry → 4; missing file → 2; install call without `ATV_BASE` → 2. The script prints `ok` and exits 0 only when all five hold.
- [ ] **Step 2: Run** `bash tools/tests/atv_install_check.sh`. Expected: FAIL (tool missing).
- [ ] **Step 3: Implement `tools/atv_install.mjs`.**
- [ ] **Step 4: Run** the check script. Expected: `ok`.
- [ ] **Step 5: `docs/rollback.md`:** archive rule (one directory, names `Player-<run>-<short commit>.ipa`, `SHA256SUMS`, the last three installed builds stay), the steps of a rollback (backup from the phone page first, then install the previous IPA, then check profiles, „Weiterschauen“, addons, account sync, then the start line of the log), the warning that an older build may not read newer data, and where `INSTALLED.log` is written. No addresses.
- [ ] **Step 6: `docs/acceptance/2026-12-05-build-5698855.md`:** one table, columns ID · step · expected · result · date. Rows from the audit: T-INV-1…T-INV-7 (`01-repository-inventory.md` §5), OPS-G1…OPS-G3 (`13-devops-release.md` §5), plus five smoke rows (start to home, play a film with resume, play an episode with next episode, profile switch, account sync „Jetzt abgleichen“). UI labels stay German in quotes. Results stay empty; the header names commit `5698855` and the IPA file name.
- [ ] **Step 7: CHANGELOG line, README line, commit.**

---

## After the tasks (controller, not a subagent)

1. Whole-branch review; full `swift test` once.
2. Ask the user before pushing `audit-w0`; CI compiles the app target (20–43 min).
3. Install the CI build, read the new lines with `tools/log_stats.py`, record the numbers as the baseline.
4. Roadmap 0.1 (install `5698855`, acceptance, then fast-forward `main` and tag) and 0.4 (local log of 21 Nov) run on the user's word, outside this plan.
