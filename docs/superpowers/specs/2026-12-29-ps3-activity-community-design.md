# PS3 games: Activity and Community

**Status:** approved on 29 December 2026.

## Why

A PS3 game's Activity is empty until its first trophy, and its Community tab in Big Picture is always blank. Both look broken. They should have real content from the first visit, before the RPCS3 work is released.

## What you see

**Activity** (desktop and Big Picture), newest first:

- Trophies you earned, by day. As today.
- **RPCS3 compatibility**: a card on the day the game's status was last set, such as "Playable" on 2 May 2026. The existing **Game news** switch hides it.

No "Up next" row of locked trophies: Steam's own games don't have one (removed at the user's request).

**Community** (Big Picture only, as for other games):

| Card | Comes from | Opens |
|---|---|---|
| Trophy wall | the trophy set | your trophies |
| Compatibility status | RPCS3's list | the game on rpcs3.net |
| Game artwork | the game's own `PIC1.PNG`, if it has one | nothing |
| Your screenshots, newest 4 | RPCS3's `screenshots/<serial>` folder | nothing |
| Forum thread | rpcs3.net | the thread |
| Wiki page | rpcs3.net | the page |

**Links:** Compatibility, Forum and Wiki also show under the play bar on the desktop, and under Game Info in Big Picture, where other games have their RetroAchievements links.

A card or link without data is left out. No invented players, comments or rarity.

## How it works

- **Status** shows at once from the list RPCS3 already keeps on this computer (`GuiConfigs/compat_database.dat`). Once rpcs3.net has answered, its saved answer is used: reading RPCS3's list takes about a second.
- **Forum and wiki links** come from `https://rpcs3.net/compatibility?api=v1&g=<serial>`, asked for when a PS3 game's page opens. The page never waits for it.
- **Exact serial only.** For a serial it doesn't know, rpcs3.net answers with a similar game. Any other serial in the answer is ignored.
- **Saved for 7 days** in the app's cache, including "not listed". After that the saved answer still shows while a new one is fetched. A failed request is not saved and shows no error.
- **Links are built in the app** from the numeric ids, never taken as addresses from the answer: `forums.rpcs3.net/thread-<id>.html` and `wiki.rpcs3.net/index.php?curid=<id>`. The app may open these three rpcs3.net hosts, over https only.
- **Pictures** load when the Community tab first opens, so the game page stays as fast as now. Only PNG files up to 8 MB, from the game itself and from that game's screenshot folder.

## Limits

- Reads RPCS3's files only; never writes to them.
- Only the serial (such as `BLUS31175`) goes to rpcs3.net: no trophies, account or user name. The README's privacy section will say this.
- Shows links to the forum and wiki, not their posts.
- Nothing changes for RetroAchievements games.
- No new settings and no new dependencies.

## Approaches

1. **Local only.** Nothing goes online, but no forum or wiki links. Recommended, not picked.
2. **Local plus online.** Adds the two links, for one small request per game each week. **Picked on 29 December 2026.**
3. **A message only.** Least work, but the pages still look bare.

## Checks

- Tests with made-up files and a fake rpcs3.net: exact serial, a similar game in the answer, not listed, offline, saved and expired answers, broken data, missing or oversized pictures, and which addresses may open.
- In Steam: both pages for Ninja Gaiden 3 with 0 trophies, without starting the game, and one RetroAchievements game to confirm it is unchanged.
- **Not verified yet:** that the three rpcs3.net pages open. The link formats match that site's own source code and the ids came from its live answer, but its bot check stopped the automated visit. They need one click each from a person.
