# PS3 Activity and Community Implementation Plan

> Built in one session, in this checkout. No commits: the checkout holds other uncommitted RPCS3 work, and the user commits.

**Goal:** A PS3 game's Activity and Community show real content from the first visit.

**Architecture:** One new Swift file reads RPCS3's list, asks rpcs3.net and reads pictures. Two new bridge methods hand that to `inject.js`, which draws it with the feed and wall cards that RetroAchievements games already use.

**Spec:** `docs/superpowers/specs/2026-12-29-ps3-activity-community-design.md`

## Constraints

- Read RPCS3's files only. Never start RPCS3 or the game. Send only the serial.
- Exact serial only. Links built from numeric ids. Hosts `rpcs3.net`, `forums.rpcs3.net`, `wiki.rpcs3.net`, https.
- Cache for 7 days, "not listed" included; failures aren't saved. PNG only, up to 8 MB, newest 4 screenshots.
- RetroAchievements games look and behave as before. No new settings or dependencies.

## Review focus (each has a test in task 1 or 2)

1. rpcs3.net answers with a similar game, or with `wiki-id: null`.
2. rpcs3.net shows its bot check: HTTP 403, or 200 with HTML.
3. An expired saved answer while offline: still shown.
4. A screenshot that isn't a PNG, is too big, or is another game's.
5. RPCS3's list is missing, damaged or has no such game.

## Task 1: Status and links

**Files:** create `Sources/RACore/RPCS3Community.swift`, `Tests/RACoreTests/RPCS3CommunityTests.swift`; change `BridgeHandler.swift` (init parameter `rpcs3: HTTPTransport = URLSessionTransport()`, `case "ps3About"`), `BridgeRouter.swift` (`isAllowedExternalURL`).

**Produces:** bridge method `ps3About {shortcut, fetch}` → `{status?, at?, day?, url?, forumURL?, wikiURL?, stale}`. `fetch: false` answers from this computer; `fetch: true` asks rpcs3.net first. `stale` says asking is worthwhile.

- [ ] Tests: local status without a request; links from the online answer; similar game ignored and saved as not listed; 403, HTML and offline not saved; expired answer kept; damaged list; the three hosts allowed, look-alikes refused.
- [ ] Run them, see them fail, implement, see them pass.

## Task 2: Pictures

**Files:** the same two new files; `BridgeHandler.swift` (`case "ps3Picture"`).

**Produces:** bridge method `ps3Picture {shortcut, index}` → data URL or null. 0 is `PIC1.PNG`; 1 to 4 are screenshots, newest first. One picture per reply keeps messages small.

- [ ] Tests: artwork from a folder and an `.iso`; newest 4 in order; other game's, non-PNG and oversized files left out; an index outside 0 to 4 gives null.
- [ ] Run them, see them fail, implement, see them pass.

## Task 3: Drawing

**Files:** `steam/inject.js`.

- [ ] `ensurePS3(p)`: calls `ps3About` once per page, again with `fetch` when stale, and loads pictures when Community first opens. State lives in `current.ps3`.
- [ ] Activity: compatibility card under the **Game news** switch.
- [ ] Community: wall, status, artwork, screenshots, forum, wiki. Links bar and Game Info links from `gameLinks`.
- [ ] Button hint for PS3 cards: "View on RPCS3's Site".

## Task 4: README, full run, package, Steam

- [ ] README: feature text, privacy section.
- [ ] All tests, release build, package and zip, then check both pages in Steam for Ninja Gaiden 3 and one RetroAchievements game, desktop and Big Picture.
