# Decision log

One entry per decision, three lines each: what was decided, why, and what follows from it. Newest entries go at the
end. The first seven are the architecture decisions (ADR-1 to ADR-7) from the analysis of 22 Nov 2026
(`docs/superpowers/analysis/2026-11-22/03-engineering-entscheidungen.md`, section 5), where context, alternatives and
migration paths are written out.

## ADR-1: App and `PlayerCore` split (22 Nov 2026)
- **Decision:** platform-independent logic lives in `Packages/PlayerCore` (Foundation only, tested on Linux); the app is a SwiftUI shell. Every rule that can be written as "state + event → next step" belongs in `PlayerCore`.
- **Why:** there is no Mac; a Linux test run takes minutes, a device round trip 15 to 20 minutes.
- **Follows:** playback flows (source fallback, next episode, input locks) move into `PlayerCore` step by step; a separate `PlaybackKit` package is not built.

## ADR-2: `AppModel` as the central model (22 Nov 2026)
- **Decision:** keep `AppModel` as the facade, but move to `@Observable` and add a profile epoch (`ProfileScope`) that invalidates profile-bound tasks.
- **Why:** with `ObservableObject` every change re-evaluates all built cards, and a profile switch clears state by hand in many places.
- **Follows:** services (progress, streams, catalogue, profiles, metadata) move out one per build; storage stays as it is.

## ADR-3: XcodeGen, builds only in CI, unsigned IPA, atvloadly for updates (22 Nov 2026)
- **Decision:** keep the chain; CI runs the `PlayerCore` tests before every build, the release text carries the IPA's SHA256, and an install shows build and commit on the TV first.
- **Why:** without a Mac and a developer account there is no alternative; the gaps were cheap to close.
- **Follows:** pinned dependencies; the app target moves to strict concurrency and Swift 6 later, in steps.

## ADR-4: Persistence and migrations (22 Nov 2026)
- **Decision:** reading never leads to overwriting: unreadable profiles open „Profile nicht lesbar“ (profiles not readable), the last two versions are kept, and decoding never fails on a single value.
- **Why:** one unknown value (for example after going back to an older build) used to replace all profiles with a default profile.
- **Follows:** keys move to the Keychain in later builds with double bookkeeping first; the stored format stays readable by build 249 until then.

## ADR-5: Own web server for the phone page (22 Nov 2026)
- **Decision:** keep the phone page, but the TV is the authority: one-time QR address bound to the first phone, sensitive changes confirmed on the TV, export without keys by default, a backup with keys only as `player-sicherung.enc` with a 12-character code (three groups of four, `XXXX-XXXX-XXXX`) shown on the TV.
- **Why:** before, the token in the address unlocked everything, including all keys, without any confirmation.
- **Follows:** one extra press on the remote for sensitive actions; no data migration.

## ADR-6: Remote log as the diagnostic path (22 Nov 2026)
- **Decision:** off by default; it sends only to the receiver chosen on the TV, signed with a shared secret set on the phone page; a log history stays on the device; measuring points are `metric:` lines with fixed names.
- **Why:** it is the only window into the running device, but any device on the network could receive titles and errors.
- **Follows:** `tools/logcollector.py` needs the secret (`PLAYERLOG_SECRET` or `--secret-file`); the log has to be turned on once after the update.

## ADR-7: Ranking and choice of sources (22 Nov 2026)
- **Decision:** the list shows the addon order (or „Smart (App)“), the automatic choice uses the app's ranking; the parser never throws or crashes.
- **Why:** the split resolves the conflict with the first spec; the weak point is parsing free text from addons.
- **Follows:** traits are computed once per stream, structured fields come before free text, addons are told apart by manifest ID.

## Interface language (23 Nov 2026)
- **Decision:** the interface stays German; the profile language only sets titles, descriptions and trailers.
- **Why:** there is no string catalogue, and the README promised English that did not exist (E-30, Q-24).
- **Follows:** README and spec say so; an English interface would be its own project.

## TVDB and MDBList lists (23 Nov 2026)
- **Decision:** the unused TVDB key field is removed from the phone page; MDBList stays for ratings only.
- **Why:** neither TVDB episode order nor MDBList lists were ever built (E-51, E-53), but both were offered.
- **Follows:** a TVDB key already stored in a profile stays there unused; no format change.

## Default sound bridge (23 Nov 2026)
- **Decision:** TrueHD, DTS and DTS-HD MA stay converted to Dolby Digital Plus 5.1 by default; the README now says so.
- **Why:** this reaches a sound system over optical or ARC; the README claimed multichannel PCM (W-A-12, W-12).
- **Follows:** 7.1 becomes 5.1 and height channels are dropped for these formats.

## Nuvio account sync (28 Nov 2026)
- **Decision:** the app can sign in to one Nuvio account per device and use it as an additional sync target next to the profile's progress source. It reads collections, addons, watch progress and watch history, and writes watch progress only (`sync_push_watch_progress`). Each local profile picks one account profile. Owner decisions:
  - The password is typed on the phone page and sealed there (ChaCha20-Poly1305 with a key carried in the QR address fragment); without sealing nothing is sent, there is no cleartext fallback.
  - Existing local progress is not uploaded at first connect; only titles played after connecting are pushed.
  - Removals stay local: "remove from continue watching" and "mark unwatched" delete nothing on the account.
  - Settings blobs (profile settings, home catalog settings) stay separate; the app keeps its own settings (D1).
  - Addons removed on the account are listed in the next import preview and asked about one by one; only addons that came from the account are offered, locally installed ones are never touched (D2).
  - A chosen account profile that gets a PIN later stops the sync until another profile is chosen (D3).
  - The first pull takes all titles, however old (D4).
- **Why:** the service's terms allow automation only through the APIs documented for public use, so the client follows the public API reference (v1.3) alone and uses no code from other clients. `NuvioEndpoint` is a closed list of 13 calls; `NuvioGuardTests` pins that list and fails when a source file names a full-replace, delete, sign-up, TV/QR login, device registry, tracker-token, provider-credential or settings call, when the service's host appears outside `NuvioClient.swift`, or when anything but `NuvioSession.swift` names the Keychain entry `nuvio.session`.
- **Follows:** the session lives only in the Keychain (device-only, in no profile and no backup); pulled progress lands in the normal progress books. Known limits:
  - Sealing protects only against a passive listener on the Wi-Fi. Someone who can change the page in transit can read the password; the key may stay in the phone browser's history; there is no forward secrecy.
  - The first progress snapshot holds at most the newest 200 rows (the server's cap); older unfinished titles from before the first connect are not imported. The watch history is read in full, in pages of 500 (20 per pass, then resumed in the next pass).
  - The scope of sign-out is not documented: it may end only this session or all sessions of the account.
  - A title marked watched by hand without a known duration is not pushed, because a push needs position and duration.
- **Whole series marked watched (owner decision 30 Nov 2026, "Ja, alle Folgen senden"):** marking a whole series watched from its tile sends every aired episode to the account as watched, through the same `sync_push_watch_progress` write (position = duration); nothing else is written. Rule (`NuvioSeriesWatched`): one metadata request per series; episodes with season ≥ 1 and episode ≥ 1 (specials left out), once each, aired = a readable `released` date at or before the time of the mark, or no readable date while a later episode in (season, episode) order has aired (a gap is filled, an undated tail is not). Length: the episode's own runtime, else the series' typical runtime; episodes without either are not sent, a series without any is not sent (both counted in the log). Episodes already watched are sent again (the upsert is newest-wins; the book cannot tell what the account has). They wait in the outbox as their own part (at most 3000 episodes; a longer series is not sent; more series evict the oldest episodes, never a playback entry) and go out playback first, 200 per request, one more push pass per full request, each chained pass after a 2 s pause (the session and the profile are checked after it); a pass that has only held episodes left (see below) starts no chained pass, and a push with nothing sendable makes no request at all. If the episode lookup does not get through (offline, no IMDb id yet), the mark waits as a pending series lookup: looked up again at later full passes, at most 2 per pass, at most 6 times after the lookup at the mark, then kept without lookups until it is 7 days old (so a lookup still running cannot add it back with a fresh count); marking the series again starts over only once those lookups are used up; at the cap of 20 pending lookups, used-up ones go first. Sign-out ("Abmelden") clears the pending series lookups together with the outbox. Refusals (4xx other than 401/429; 401, 429, 5xx, offline and cancel never count): a playback entry refused alone keeps its three attempts. A series episode refused alone gets a strike and is held out of every push for 6 hours; refused alone again after the hold, it is dropped (two strikes). The first time an episode of a series is refused alone in a pass, the series is judged as a whole: the first, middle and last of its queued episodes (in send order) are sent alone, within the pass's budget of 24 requests after the first (so at most 25 push requests per pass); if all three are refused, the series is held for 6 hours (its strike time is stored in the state, the log counts "Serien zurückgestellt"), and only when the same probe is refused again after the hold are all its queued episodes dropped (counted as "verworfen"); if any is accepted, the halving goes on for the refused ones. A held series never blocks playback entries or other series. Strikes live in the outbox under their own keys (older builds ignore them), go with sign-out, an account or profile change, a removal of the title and the 30-day age limit, move with a re-key, and a series marked again starts without them. Accepted consequence: a series the account keeps refusing is dropped after the second refusal 6 hours later, and the local whole-series marker stays "watched" without the account having the episodes; a short blanket refusal (minutes, not hours) drops nothing. Un-marking the series drops its unsent episodes; what was sent stays on the account ("Nein, nur lokal"). The hold is measured on the device clock: a clock set back restarts the hold; a clock that jumps forward by the hold or more ends it early (accepted, wall-clock time cannot tell that from a real wait).
  - **`last_watched` = air date (owner decision 30 Nov 2026, "Ausstrahlungsdatum"):** each episode is sent with its air instant as `last_watched` (the readable `released`; a plain date is 00:00 UTC), not the time of the mark. A date before 1970-01-02T00:00:00Z is taken as no date at all (placeholders such as 0001-01-01, 1900-01-01 or the epoch itself): it does not count as aired and does not pull in undated episodes before it, so `last_watched` is always a positive epoch ms; accepted: a series that aired entirely before 1970 is not sent (counted as "ohne Ausstrahlungsdatum"). An episode included through the gap rule takes the date of the nearest earlier dated episode in (season, episode) order, else of the nearest later one; what counts as aired is judged at the time of the mark, so an episode that aired between the mark and a later (retried) lookup is not sent, and no time sent is later than the mark. An episode with no plausible date at all is not sent (counted as "ohne Ausstrahlungsdatum"). Reason: the account's progress snapshot returns only the newest 200 rows; a long series stamped with the mark time would push the user's older in-progress titles out of that window for other devices and fresh sign-ins. Accepted downside: where the account already holds a newer row for an episode (a progress row of a play), that row wins and the episode stays "in progress" there; server behaviour with old `last_watched` values is untested. Locally nothing changes: the book's whole-series marker keeps the time of the mark (so the echo of the pushed rows, older than the marker, stays out of the book), and the outbox decides latest-wins, tombstones and the lookup retry with the mark time; queue age (30 days) and the eviction order use the time the episodes were queued, never their air dates. Single titles marked watched keep the time of the mark.
