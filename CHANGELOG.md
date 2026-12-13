# ZonkyTracker changelog

Version numbers: **1.0** is the first release. **1.1, 1.2, 1.3...** are fixes and small improvements.
**2.0, 3.0...** are big changes.

## 2.9
- The minimap button is now **off by default**, for a cleaner minimap and compatibility with any UI. Everything is in `/zonky`. Turn the button on with `/zonky minimap` or in the options window. If you already had it on, it stays on.

## 2.8
- Three optional extras, all **off** by default (the default is still: only quests whose objectives are on the map you stand on): **Keep quests ready to turn in**, **Keep the quest I am following**, **Include the parent map** (inside a cave or sub-map, also the zone's quests).
- `/zonky zone` says when a quest stays because of one of these options.

## 2.7
- **Quests that the game (or Questie, or a click) adds to the tracker later no longer stay.** Before, the tracker was only cleaned when you changed zone and every 15 minutes, so a quest from another map that the game re-tracked when you made progress on it (killing a mob, looting an item) stayed until the next clean. Now, a moment after anything adds a quest to the tracker, the ones that are not on your map are removed. This pass never adds quests and does nothing inside instances, in combat (it waits for the end of the fight), without map data, or right after a clean while the map data settles.
- **The option "Include the zone's dungeons" is gone.** It tracked quests grouped under a dungeon's name even when their objectives were inside the dungeon (another map). Inside a dungeon, its own quests are still tracked.

## 2.6
- Only the map you are **literally standing on** counts. Its parent maps are no longer included, and quests the game only draws on your map as a pointer to a neighbouring or child map are ignored. Inside a cave or sub-map, only that sub-map's quests stay.
- If the game says a quest leads to another map (its next waypoint), it is not tracked even when the map lists a pin for it.
- `/zonky zone` shows your map (name and id), how many quests have objectives on it and how many were ignored as pointers. For each tracked quest it also shows its map pin, its waypoint and on which zone maps of the continent the game lists it.

## 2.5
- Quests now follow where you **do** them: a quest stays on the tracker only if its objectives (or turn-in) are on the map you are in. Where you got it, or its quest log group ("Warrior"...), no longer matters.
- The quest with the target marker (super-tracked) is cleared too when it is not from this zone, so it no longer stays stuck while you fly over other zones.

## 2.1
- **Entering a zone now does exactly what Apply now does:** the tracker is left with only that zone's quests. Before, the automatic run was softer than Apply: it kept quests you had tracked by hand in other zones and did not re-add quests you had untracked, so the tracker could still show other zones.
- Faster: it acts 0.3 s after the zone change (was 1.5 s) and checks again 2.5 s later in case the game had not finished switching.
- New option **Keep quests I track by hand** (off by default) brings back the old soft behaviour for automatic cleaning. Apply now always cleans everything.

## 2.0
Reliability release.
- **Upgrading from 1.x:** the first time you log in with 2.0 it forgets the list of quests older versions had saved as "tracked by you" and cleans the tracker once, so old hand-tracked quests from other zones go away.
- **Fresh install:** the first login cleans the tracker (everything tracked before, from any zone, is removed) so it starts right.
- **Apply now always works**, even if the automatic cleaning is switched off in the options.
- **Quests the game tracks by itself** when you accept them are now treated as automatic (not "yours"), so they get cleaned when you leave their zone.
- **Login:** if the quest log or the zone name is not loaded yet, it waits and retries a few times instead of doing nothing (this was the likely cause of "0 tracked, 0 removed").
- It never cleans when the zone name is empty (loading screens), so it can no longer wipe your tracker by mistake.
- `/zonky zone` now also says whether your game provides the map data for objectives, and prints the addon version, game version, language and API in use, so problems are easy to report.
- The options window shows the version.
- **Quests whose objectives are in this zone** but are listed under another zone (for example one you got in Undercity that is done in Stranglethorn) now count as part of this zone, using the game's map data. It is kept and tracked here, and removed when you leave. Needs a game that provides it; otherwise it falls back to the quest log groups.
- **Flight paths:** it now updates while you fly, every time you enter a new zone, so you see that zone's quests before landing.

## 1.0
- Keeps your quest tracker clean: when you change zone (or log in, or land from a flight) it removes the quests of other zones and tracks the ones of the zone you are in.
- **Apply now** button and `/zonky apply` (or `/zt apply`): clean right away, removing everything that is not from this zone.
- Automatic cleanups respect the quests you tracked by hand.
- Optional extras, all off by default: include the zone's dungeons, keep quests ready to turn in, chat messages.
- No dependencies: it works with the Blizzard tracker, Questie, DaylightUI and others.
- `/zonky zone` shows what it detects and why each tracked quest stays.
- Windows EZ installer (`Install_ZonkyTracker.bat`).
