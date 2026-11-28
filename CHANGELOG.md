# Changelog

## 1.0.3

- Training before you have the level: a "Level 16: train new druid ranks" step no longer stops
  the route while you are still 15. Once you reach 16, a "Train: level 16 druid ranks" line with
  a checkbox shows under the step until you tick it or do a later training step. It names the
  right trainer: Bloodhoof Village below level 10, Thunder Bluff, and Moonglade once you know
  Teleport: Moonglade. Every postponed level is kept, so one never hides another; a tick can be
  undone while the step is still on screen.
- A Moonglade or Thunder Bluff trip right after a training you passed says "You can train here
  once you reach level N".
- Druid class quests you cannot take yet: the pickup step says "Wait: grind to level 16 here
  (40% of level 15 to go), then go to Turak Runetotem in Thunder Bluff for A Lesson to Learn"
  instead of waiting silently (and suggests no flight meanwhile).
- "Reach level" steps show how much of the level is left.

## 1.0.2

Fixes from an independent review of 1.0.1, and more help with travel: hand-ins on the way, flight paths and your hearthstone.

- A quest picked up out of route order no longer gets the guide stuck on a pickup step that also
  holds a quest you abandoned or skipped earlier.
- /reload in the middle of an out-of-order quest keeps you on it (it used to jump ahead and drop it).
- "Find my place" and `/emg resume` during an out-of-order quest work out your place normally
  (they could send you to the last step), and an old out-of-order trip is forgotten after a guide
  update.
- No "going back to it" message for a step the guide skips anyway (a dungeon you have outlevelled,
  an optional item pickup).
- Quest item buttons in combat: a button whose quest row moved, scrolled away or was hidden with
  the panel goes invisible until combat ends, instead of showing over the wrong row. (The game
  does not let addons stop clicks on these buttons in combat: clicking where it was still uses
  that item until the fight ends.)
- The mouse wheel zooms the camera over the panel again; the panel only takes it when it has
  something to scroll.
- "Do these N quests" no longer counts quests you already handed in.
- Hand it in on the way: when a quest of the batch you are on is finished and the NPC who takes it
  is closer than everything you still have to do, the arrow leads there first and the panel says
  "<NPC> is close: hand in <quest> now" (only when nothing else that NPC takes is left
  unfinished, so you are not sent back later).
- On a batch step the coordinates under the step text follow the arrow (the quest it leads to,
  or the NPC for a hand-in on the way), instead of always showing the batch's first quest.
- The green tick of a finished quest sits after its name, on the text line, as on pickup and
  hand-in steps; a quest that is already done there has no skip checkbox.
- Hearthstone tips check where your hearthstone really is: "Use your hearthstone (set to X)" is
  left out when it is set somewhere else, and when it is not set at the inn a Teleport: Moonglade
  tip names, that tip says to travel back instead of hearthing back.
- Standing at the inn of a hub the route hearths you back to, with your hearthstone set somewhere
  else (you started past the route's "set your hearthstone" step, or moved it since), the panel
  suggests setting it there.
- Flight suggestions: when you know a flight path near you and one near where the guide sends
  you, and flying saves a good part of the way, the panel says "Fly from Ratchet to Crossroads"
  (not when Teleport: Moonglade or your hearthstone gets you there). The guide learns your flight
  paths each time you open a flight master's map (open one once to get started).
- Passing a flight master whose flight path you have not picked up yet, the panel says "Flight
  path here: talk to <NPC> to pick it up" (Horde and neutral flight masters, from QuestieDB data;
  until the guide has learned any of your paths it asks you to open the flight map once instead).

## 1.0.1

- Quests picked up out of route order are handled by themselves: accept a quest whose steps the
  route has passed (an item-started quest like Chen's Empty Keg, looted late) and the guide goes
  back to it, shows only that quest and its follow-ups, then returns to where you were. Handing in
  a quest whose follow-up the route has passed works the same way.
- "Ready to hand in" only lists finished quests of the batch you are on.
- A batch step counts only the quests you actually have: "Do these 6 quests" becomes "Do these 2
  quests" when you carry two of them (quests you never picked up or skipped are not counted).
- The "Coming up" section is gone.
- A tidier header: the icon spans the title and chapter lines, which line up; the arrow and its
  distance have the top-right corner to themselves, ending on the same edge as the step text,
  which starts a little lower and uses the full width.
  The gear icon is gone - right-click the panel (or /emg options) for the settings.
- New "Panel width" setting (260-520 px, or `/emg width`) next to "Panel max height"; the outline
  preview shows the new size while you change either. The panel is now 350 px wide by default.

## 1.0.0

First release.

If you run into a problem, comment on the CurseForge page or open an issue at
https://github.com/RNYR/EarthmothersGuide/issues - the output of `/emg status` or
`/emg check <questID>` helps.

Route
- 1-60 Tauren Druid route for WoW: Forever in 12 chapters, including Riverglades, Shen'dralas,
  Mount Hyjal and the new Forever dungeons.
- Druid class quests: Bear Form, Cure Poison, Aquatic Form, the new Cat Form chain, Travel Form,
  Dire Bear Form and the Torwa Pathfinder chain.
- Dungeons are part of the route, each reached inside its level range so you can queue with the
  group finder; if you are already above a dungeon's range, its steps are skipped.
- Quest batches as one checklist step; "Also carrying", "Coming up" and "Ready to hand in"
  sections. Escort and event quests have their own step.
- Hearthstone suggestions, travel steps with how to get there, detours for hand-ins that would
  lose XP, and Teleport: Moonglade tips (reputation-aware Timbermaw tunnel tip).
- Quests up to 4 levels above you are part of the route; level pacing simulated from real Forever
  quest XP (kill XP and dungeon runs are stated assumptions), with one short "grind to level" step.
- Never more than 20 quests in your log at once.

Panel
- Built-in arrow to the nearest unfinished objective, and a Blizzard map pin.
- Replaces Blizzard's quest tracker under the minimap while the guide is shown (combat-safe).
- A checkbox beside every quest skips just that quest; Done checkbox for notes.
- Quest item buttons beside their quest, as in Blizzard's quest tracker.
- "Panel max height" setting with a preview outline; longer steps scroll.
- Settings page with a route browser; compact mode; profession quest toggle.

Smart about where you are
- Starts where your character is: reads your level and finished quests.
- Skips quests once they turn grey (the game's grey rule); a grey chain start stays only while
  the rest of the chain is worth doing.
- Waits for the quest log to load at login; a step you chose by hand survives /reload.
- Quests started by looted items are optional "Look out for" pickups.
- Warns when a step's quests are 3 or more levels above you.

Licensed GPL-3.0-only, matching the GPLv3 terms the quest data is used under.
