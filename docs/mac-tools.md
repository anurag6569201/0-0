# The Mac as a toolbox

How fighters in [Dock Fight](dock-fight.md) pick up and use the things on your Mac. **Dock icons** and
[drawn weapons](draw-and-use.md) are built. Everything else here is an idea.

## The idea

Everything on the screen is a real object to them. The Dock is a weapon rack, windows are walls and ledges, and the
menu bar is a beam to hang from. A [power](powers.md) is a special move. A **tool** is something you hold.

At the pet's size 175 points are one metre, so a 64-point Dock icon is a tile about 37 cm wide: a small shield,
or something heavy to throw.

## How using a tool works

1. **Reach for it.** This takes time, so the opponent can stop you.
2. **Take it.** One key grabs it. The icon lifts out of the Dock with weight, and the arm sags a little.
3. **Use it.** The same few keys work for every tool: **hit, block, throw**, and **hold to use its power**.
4. **Lose it.** It cracks and breaks after about three hits, or gets knocked out of your hand.
5. **Anyone can pick it up.** A dropped tool lies on the floor, so your opponent can use your own app against you.

It is always a copy. The real app, file or window stays where it is, and keeps working.

## What each thing becomes

| On your Mac | In their hands |
|---|---|
| **Dock icon** | Shield, heavy tile to throw, and the key to that app's power |
| **Mouse pointer** | A spear. The rarest weapon |
| **Window** | Cover, a ledge, or a weight to pull down with the hook |
| **Title bar** | Breaks off a smashed window and becomes a long club |
| **Glass pieces** | Sharp things on the floor: step carefully, or kick them at someone |
| **Menu bar** | A beam to swing from for a flying kick |
| **Folder** | Opens to catch a thrown app, then throws it back |
| **Trash** | The bin itself: put it over their head, or throw back what is inside |
| **Scroll bar** | A staff |
| **Notification** | A flat card that slides in from the corner and hits whoever stands there |
| **Charging cable** | A whip, or a rope to trip them |

## Your Mac's state changes the fight

| If your Mac... | Then... |
|---|---|
| is charging | your fighter recovers energy faster |
| is under 20 % battery | your fighter tires sooner, but the last hit is stronger |
| is running hot | tools glow and hurt to hold for long |
| has many apps open | you have more to grab, and more clutter in your way |
| is in Dark Mode | the fight starts at night |
| has the sound turned up | the bass drop is stronger |

Online, each of these should be small, or off, so nobody wins because of their battery.

## Example: ten seconds of a fight

You run to the Dock and pull out Spotify. They throw Excel, and you block it with Spotify, which cracks. You hold the
key: the bass drop knocks them into a window and the glass breaks. They pick up the title bar and swing. You grab the
menu bar, swing over them and kick them through the edge of the screen on to the next Desktop.

## What the app can read

| Thing | Permission | Today |
|---|---|---|
| Window positions | None | Already used for climbing and standing |
| Pointer position | None | Already used |
| App icons | None | Already used when a window breaks without a picture |
| Which apps are in the Dock | None | Already used |
| Battery, charging, heat, volume, Dark Mode | None expected | To build |
| Exact place of each Dock icon | Accessibility, which the kick already asks for | To build |
| Real picture of a window | Screen Recording, already asked for | Already used |
| What is in the Trash | Probably Full Disk Access | Do not ask. Use invented rubbish |
| What a notification says | No proper way | Do not try. Use invented ones |

Players choose which apps can appear. Names of files, messages and documents never become part of a fight.

## What to build next

The **title bar club**, because windows already break.
