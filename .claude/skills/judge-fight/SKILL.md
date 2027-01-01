---
name: judge-fight
description: Makes Dock Fight and the desktop pet look, move, sound and feel professional by filming them, judging the film strictly and fixing the worst flaw first. Use it for anything about quality in this repository - when a movement looks stiff, wrong or cheap, when bodies pass through each other, when a fight feels unfair, when a sound is bad, when new recordings, sounds, characters or powers are added, and before calling any change to Pet/Fight finished, even if nobody asked for a review.
---

# Judge the fight

Green checks do not mean it looks good. In this project every check was green while kicks went through heads, a boxer never
boxed, and bodies hung in the air after a fall. All of that was plain to see on film. So look first, and then make a number out of
what you saw, so that it cannot come back.

## The loop

1. **Build and film.** The same seed makes the same fight, so always film the same pairs before and after a change.

   ```bash
   Tools/judge/build.sh
   Tools/judge/film.sh before kachujin michelle 5 hard 18
   ```

   It lists every hit with its frame. Film at least three pairs, so that all six bodies are seen: what fits one often does not fit
   another.

2. **Look at it in steps.** A single picture hides what is wrong with a movement.

   ```bash
   Tools/judge/strip.py before 340 7 18                  # a blow and the answer to it
   Tools/judge/strip.py before 394 2 12 --columns 4 --width 640 --crop 1000   # do they really touch, and in the right place?
   Tools/judge/strip.py before 120 30 30 --columns 10 --width 256             # the flow of a whole round
   ```

3. **Judge like a stranger who has just paid for it.** Write down the ten worst things, worst first, and nothing that is good.
   Praise makes the list shorter than it should be. Go through: contact, weight, feet on the floor, falls, distance and rhythm,
   variety, whether the style of each fighter shows, cloth and hair, things that are in the way, sound.

4. **Make a number of the worst one** and add it as a line to `Pet/Fight/Stage/FightCheck.swift`, with a limit it fails now.
   Guessing at the cause has gone wrong here more often than not, so measure what the bodies really do before changing anything.
   `--why` prints where it happens, and `--part` runs only some of the checks:

   ```bash
   build/judge/Build/Products/Debug/Pet.app/Contents/MacOS/Pet --check-fight 24 --part look,balance --why
   ```

5. **Fix the cause, not the picture.** Then film the same fight again and compare. If the number is better and the film is not, the
   number was the wrong one.

6. **Start again at 3.** Stop when a new list has nothing on it that a player would notice at normal speed.

Before it is finished, run `--check-fight 24` completely, play every mode once with `--fight-pilot` (see the README), and build Debug
and Release as well.

## What the user wants from it

Realistic and professional. No cartoon effects, no smoke, no sparks. Human limits and real gravity. Damage lasts. Everybody keeps
their own body. Both sides are exactly equal. No sliding feet, no jolts, nothing that holds up the picture. New clips come from
Mixamo and are never committed, see `docs/fight-recordings.md`.

## What went wrong before, and why

| What you see | What it was |
|---|---|
| One side wins more often | Anything that is not the same for both. `--why` lists every blow from the left and from the right. Depth is only for the eye: `Fighter.depth`, never `root.x` |
| Legs trade places or cut through each other | They have to stay in front of or behind each other: `Match.sortLegs` |
| A body hangs above the floor or sinks in | The recording was made with other legs: `Recording.grounded`, and `standing` for feet that carry nobody |
| Everybody only kicks | The distance the computer likes: `Style.nearness` |
| The same blow three times | Left-over buttons in `Brain.plan` |
| Somebody crumples in a heap | Physics alone. Use a recorded fall: `MotionSet.Drop` |
| An arm or a leg goes through a body | `--check-fight --part solid`. `--fightlab close` draws the moment, `story` shows what the solver did |
| A joint bends like no human one | `Anatomy`, and `--part joints` |
| A joint jumps in one step | Two ways to the same place near a limit. Compare joint angles, and never mix straight through the body |
| Somebody hovers, or drops too quickly | `--part flights`. A standing foot taken for a jump (`Recording.init`), or the speed of play bending gravity (`Fall`) |
| Feet stand in things on the floor | `Thing.lane`, and `--part floor` |
| A prop cuts through people | It has to be simulated like they are, see `Board` |
| Cloth or hair is stiff | It hangs on one bone. Give it joints of its own in `Strands` |
| A sound is cheap | Look at it: `Tools/judge/sounds.py`. A straight bright line is an artificial hum |
| The picture stops for a tenth of a second | The graphics card sees something for the first time. Add it to `ArenaView.warmUp`. `--fight-pilot solo` lists late pictures with what came just before |
| The replay misses the best part | `ReplayClock` goes by the time in the fight, and recorded falls take up to 2.4 seconds |

## Rules for the tools

Films and checks never show a window and never take the keyboard or the mouse, so they can run while the user works. Keep it that way:
`--fight-pilot` is the only one that uses the real screen. Everything they write goes to `build/`, which git ignores. Keep it there,
because the pictures show characters from Mixamo.
