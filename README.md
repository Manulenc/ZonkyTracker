# ZonkyTracker

For **WoW Forever** (1.60.1, interface 16001).

Tracks only the quests whose objectives are on the map you are standing on. When you change zone it removes the others
from your tracker and tracks the ones of this map. A quest you accepted somewhere else but do here counts; one you
accepted here but do in another map does not.

- **Light:** no polling, no OnUpdate. It only runs when you change zone, log in, enter or leave an instance, fly into a new zone, once every 15 minutes (not in combat), and for a moment when something adds a quest to the tracker (the game does it by itself when you make progress on a quest). That last pass only removes quests that are not on your map; it never adds. The only script that ever runs outside those moments is the one while you drag the minimap button.
- **Follows the objectives:** a quest listed under another zone (for example one from Undercity that you finish in Stranglethorn) counts as part of the zone where its objectives are, if your game provides that map data.
- **Works with any tracker:** it uses the game's own tracked-quest list, so it works with Blizzard's tracker, Questie, DaylightUI, etc. It does not depend on any other addon. (If your tracker has its own filter, such as an "All / This zone" button, leave it on "All": ZonkyTracker already decides what is tracked.)
- **Full clean on every zone:** entering a zone does the same as **Apply now**: only that zone's quests stay tracked, no exceptions (not even finished quests of other zones). If you have nothing in the zone, the tracker is left empty. It also does this by itself every 15 minutes (not in combat). In between, a quest from another map that gets tracked (by the game, Questie, a click) is removed again after a moment; quests of this map that you untrack by hand stay untracked until the next clean.

## Installation
Copy the `ZonkyTracker` folder to `Interface\AddOns\` in your game folder.

Then restart the game (or type `/reload` if it was already open).

## What it does by default
Keeps your tracker clean: when you change zone it removes the quests of other zones and tracks the ones of the zone you are in. That is all. Extras are off until you tick them. For a manual cleanup at any time press **Apply now** or type `/zonky apply`.

## Options
`/zonky` opens a small window (movable, closes with ESC):
- **Enabled**
- **Keep quests ready to turn in** (off): finished quests stay tracked even on another map.
- **Keep the quest I am following** (off): the quest with the arrow/target marker stays wherever you are.
- **Include the parent map** (off): inside a cave or sub-map, also the quests of the zone that contains it.
- **Minimap button** (on by default): left-click cleans the tracker now, right-click opens this window, drag to move it. Also `/zonky minimap`.
- Buttons **Apply now** (clean right away: removes every tracked quest that is not on this map, also the ones you tracked by hand, and tracks this map's) and **Show details**.

## Commands
- `/zonky` (or `/zt`): open the options.
- `/zonky apply` (or `/zt apply`): same as the **Apply now** button. Cleans right away, without waiting for a zone change, and removes every tracked quest that is not from this zone, also the ones you tracked by hand.
- `/zonky zone`: show which zone it detects and how many quests match.
- `/zonky on` / `/zonky off`: enable or disable.
- `/zonky minimap`: show or hide the minimap button.

## If something does not work
- **It does not show in the addon list, or says "out of date":** on the character select screen, open AddOns and tick "Load out of date AddOns".
- **It tracks nothing in a zone:** `/zonky zone` shows which zone it detects and the names of the groups in your quest log. If the zone name does not match any group, that is why.
- **"0 tracked, 0 removed":** the line under it says why. Either none of your quests is grouped under this zone (compare the names it prints with `/zonky zone`), your quest log is empty, or the quests of the zone are already tracked.
- **Apply does not untrack a quest:** it prints `could not untrack: ...`. `/zonky zone` lists every tracked quest and why it stays (it belongs to this zone, or the game would not let go of it). Send that list to the author.
- **Some quests are missing:** the game has a limit on tracked quests. `/zonky apply` tells you how many did not fit. Untrack one you do not need and they get added on the next zone change or `/zonky apply`. `/zonky apply` also re-adds quests of the zone that you had untracked.
- **A quest of another zone disappears from my tracker:** that is the point: the tracker holds only the quests of the zone you are in, also the ones ready to turn in. Open your quest log (or the map's quest list) to see all of them.
- **Flying:** it also updates during a flight: each zone you fly into swaps the tracker to that zone's quests, so you know what you have before landing.

## Limits
- It only works with quests you have already accepted.
- Only the options are saved (for the whole account).
- The game has a limit on tracked quests at a time. The addon does not assume a number: it adds quests until the game refuses one. If the zone has more quests than fit, the first ones in your quest log are used.
- A quest counts for a zone by where its objectives (or its turn-in) are on the map, so a quest you got in one zone but do in another shows up in the one where you do it. If the game gives no map data, it falls back to the zone name the game puts as the title of each group in the quest log.
