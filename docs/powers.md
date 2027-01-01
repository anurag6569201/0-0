# Powers and bosses

What the powers in [Dock Fight](dock-fight.md) do, and more ideas.

## What makes a good power

1. **You know it from your Mac.** The joke needs no explanation.
2. **It is physical.** It has weight, light and contact, so it looks as real as the kick.
3. **You see it coming.** The opponent gets a moment to react.
4. **It has an answer.** Something always dodges, blocks or punishes it.

## App powers

They go by *type* of app, so every app works without being set up. An app has to rest for a while after it was used.

| Type | Power | What happens | The answer |
|---|---|---|---|
| Calendar | Meeting | Calendar pages drop around them, and they are stuck | Move before they land, or press buttons to get out |
| Mail | Full Inbox | Mail pours down and piles up | Step out of it |
| Chat | Notifications | Five banners fly in, one after the other | Guard, or step aside |
| Video call | On Mute | No apps and no powers for a while | Use your fists |
| Browser | Too Many Tabs | A stack of tabs on their back slows them down | Guard until it passes |
| Music | Bass Drop | A shock through the floor throws them back | Guard, or be far away |
| Photos | Flash | Blinds anyone who looks | Guard or duck |
| Developer tool | Building… | Takes a moment, then the next blow is huge | Hit them while they build |
| Terminal | sudo | The next blow cannot be blocked | Move |
| Maps | Dropped Pin | Comes down where they are standing | Watch its shadow |
| Notes | Sticky Notes | Notes on the floor hold on to their feet | Step over them |
| Finder, cleaners | Empty Trash | Pulls them in | Dash away |
| Passwords, utilities | Vault | Nothing gets through from the front | Wait it out |
| Cloud storage | Backup | Gives back some of the health just lost | Hit them before it is done |
| Everything else | Heavyweight | Thrown, it hits twice as hard | Duck, or step aside |

`Pet/Fight/Core/Power.swift` decides which app is which.

## Mac powers

Each fighter picks one. It takes a full bar.

| Power | What happens | The answer |
|---|---|---|
| **Undo** | You run backwards through your last three seconds and get that health back | Be there when they arrive |
| **Window Drop** | You pull a window down on their head | Watch its shadow, and step away |
| **Beach Ball** | They stop responding for a moment | Guard when they raise their hand |
| **Dark Mode** | The light goes out and only the edges of the bodies can be seen | Watch those edges |

**Force Quit** is for everyone. With a full bar and an opponent who is nearly done, it ends the round.

## Bosses

They wait at the end of the arcade. Each one is an annoyance everyone knows.

| Boss | How it fights |
|---|---|
| **The Inbox** | Recovers whenever you leave it alone, and mail keeps coming |
| **47 Tabs** | Comes back twice, faster every time |
| **The Meeting** | Slow and endless. Stand still, and you are in it |
| **The Update** | Restarting in 40 seconds. Win before it does |
| **Monday** | Unfairly strong. Only on Mondays |

## Combos worth finding

- **Notes, then Window Drop:** their feet are stuck as the window comes down.
- **Too Many Tabs, then Building…:** buys time for the huge hit.
- **Dark Mode, then Photos:** nobody sees the flash coming.

## Ideas that are not built

**Powers**

| Power | What happens |
|---|---|
| Desktop knock-through | A huge kick sends them through the edge on to the next Desktop, and the fight follows |
| Dock bounce | The Dock icon under them jumps and launches them |
| Minimize | They are pulled down towards the Dock and must fight their way out |
| Copy and Paste | You use the last power they used on you |
| Do Not Disturb | The next power does nothing to you |
| Spreadsheet | Cells rise from the floor as a wall or steps |
| VPN | A decoy takes the hit. It has no shadow |
| Clock | They move in slow motion for a moment |

**Reasons to come back**

- **Break fights.** A 60-second match when a timer ends.
- **Sparring.** Two characters train quietly in a corner while you work.
- **Weekly rule:** one app banned, or everyone on the same five apps.
- **Unlocks by playing:** outfits, belts and entrances. Never more strength.
