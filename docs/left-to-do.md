# Left to do: joints, solid bodies and the online duel

Written on 2027-01-01 for whoever goes on with it. Read [CLAUDE.md](../CLAUDE.md) first: it has the rules, the build and the checks. For
anything that changes how something looks or moves, use the `judge-fight` skill in `.claude/skills`.

## Where it stands

- All six characters have human joint limits and solid bodies, in the fight and on the desktop. Falls and jumps follow real gravity.
- `--check-fight 24`, `--check-world`, `KickCheck` and `WorldCheck` pass. Debug and Release build. Every mode ran through on the real
  screen, apart from one online duel (task 1).
- **Nothing is committed.** The working tree also holds earlier changes by the owner. Do not undo or clean up anything there. Commit and
  push only when the owner asks, and never anything under `Pet/Assets.scnassets`.

| File | What it does |
|---|---|
| `Pet/Fight/Motion/Anatomy.swift` | How far every joint goes |
| `Pet/Characters/Flesh.swift` | Measures the real skin of a character |
| `Pet/Characters/SolidBodies.swift` | The solver: turns joints until nothing is inside a body |
| `Pet/Characters/PetSolid.swift` | Uses both for the desktop pet |
| `Pet/Fight/Stage/SolidStage.swift` | Uses the solver for the two fighters. Only for the eye, never part of a `Match` |
| `Pet/Fight/Motion/Fall.swift`, `Blend.swift` | Falls at the speed of gravity, also for somebody hit in a jump |

## 1. An online duel breaks off when direct Wi-Fi drops

**What happens.** In one of four test duels neither side got the word that the other was ready. Both waited, and about 20 seconds after the line was lost
both were back in the lobby.

**Cause, from the system log.** The connection ran over `awdl0`, the direct Wi-Fi between Macs. macOS dropped that route 2.8 seconds after
connecting (`unsatisfied (No network route)`), and 20 seconds later reading failed with `No route to host`. The normal Wi-Fi (`en0`) was
there all the time. This is not new and has nothing to do with the bodies.

**Where.** `Pet/Fight/Menu/FightLink.swift`: `parameters(_:)` sets `includePeerToPeer`, and `use(_:)` only reacts to `.failed` and
`.waiting`, not to a path that is lost. What was lost is not sent again. The waiting is in `FightGame.callTogether()`.

**Ideas, not tried yet.** Use the shared network first and direct Wi-Fi only when there is none. Notice a lost path at once, connect again
with the same room code, and send the last words again.

**Done when** ten duels in a row finish, one of them with the line cut on purpose, and both sides still have the same check numbers.

## 2. Pet clips that are jerkier than before

In 25 of 1,188 clips a joint makes a harder jolt than in the original animation. The numbers are the hardest jolt, before and after.

| Clip | Who |
|---|---|
| `dance/Breakdance Pack/breakdance uprock to ground (2)` | Michelle 26 → 63 |
| `kick/flying-kick` | Kachujin 23 → 49, Ninja 25 → 42 |
| `dance/Breakdance Pack/breakdance ending 2` | Michelle 25 → 44 |
| `fight/spin-across` | Ninja 23 → 42 |
| `fight/zombie-get-up` | Ninja 8 → 24, Aj 7 → 21 |
| `fight/zombie-kick` | Michelle 13 → 26, Zombie 12 → 23, Jackie 12 → 20 |
| `climbing/climbing-rope` | Zombie 8 → 18, Kachujin 8 → 14, Ninja 9 → 14, Aj 6 → 12 |
| `fight/punch-down` | Michelle 7 → 17 |
| `dance/Breakdance Pack/breakdance ending 1` | Ninja 18 → 27 |
| `sleeping/lying-down` | Michelle 3 → 7 |
| `idle-state/arm-stretching`, `idle-state/neck-stretching`, `dance/Free Test Pack/idle` | Zombie, 0–2 → 5–7 |
| `idle-state/standard-idle-2`, `neutral-idle`, `neck-stretching`, `mouse_behavior/thoughtful-head-nod`, `fight/bow` | Ninja, below 1 → 4–5 |

Start with the rope and the flying kick, because the kick app uses such moves all the time, and with the idle clips, because they run most
of the time.

**Look here first.** The last change made feet firm up to 6 cm above the floor, letting go by 11 cm (`Ease.ramp(high, 6, 11)` in
`PetSolid.apply`), and added a lift out of the floor after the solver. Flying kicks came on to this list after that. That is only a
suspicion. Before it was `(1.5, 6)`, and then feet went up to 19 points into the floor when landing from a stamp, so check both.

**Done when** no clip used by the pet or the kick jolts noticeably harder than the original, and it looks calm in motion.

## 3. Small overlaps that are left

More than 3 cm inside the own body, as a share of the time over all 199 clips: Jackie 0.4 %, Kachujin 0.6 %, Ninja 0.7 %, Michelle 0.9 %,
Aj 0.9 %, Zombie 2.0 %. The worst ones:

| Clip | What | How deep |
|---|---|---|
| `climbing/climbing-rope` | Aj: forearm in the other arm, 92 % of the clip | 4.6 cm |
| `wall-sit/enjoying-while-sitting-in-wall` | Ninja and Zombie: upper arm in the trunk, most of the clip | 3 cm |
| `fight/bow` | Michelle: leg in leg | 2.6 cm |
| `fight/fly-back` | Zombie: leg in the trunk | 4.0 cm |
| `breakdance footwork to idle`, and `(2)` | Michelle and Zombie: leg in leg | up to 8.5 cm |
| `flair`, `crossleg freeze` | Michelle and Zombie: leg in leg | up to 6.1 cm |
| `meia lua de compasso back`, `skinning test` | Zombie: leg in the trunk | up to 7.6 cm |
| `breakdance 1990 (2)` | Aj: forearm in the head | 3.4 cm |
| `sleeping/laying-sleeping`, `laying-nodding` | Zombie: forearm resting in the trunk | 1.6 cm |

In a fight: own body 1.2 % of the time, the other one 0.8 %, held things 0.1 %. An upper arm against the chest and two thighs side by side
touch on real people too, so zero is not the goal.

## 4. Smaller things in the fight

- Biggest jump of a joint in one sixtieth of a second: 31 cm (Zombie, right foot, as a low kick begins). Most of what is left are feet that
  let go of the floor. The check allows 37.
- A joint is beyond its limit for 0.26 % of the time, and by 47 % at most (an arm of Jackie on guard).
- Legs of the two fighters are in each other for 1.2 % of the time.

## 5. Older things, seen on the way

- `--sweep 12 --seed 3` reports landings with 18 g and 23 g after a stamp (windows 9 and 11). It was the same before the solid bodies.
- Compiler warnings in `FilmStudio.swift`, `FightPilot.swift` and `FightLab.swift`. All three are development aids.
- Solo on the real screen had 18 late pictures out of 3,083, one of them 214 ms. Other copies were running at the same time, so measure it
  alone first.

## How to check

```bash
Tools/judge/build.sh
P=build/judge/Build/Products/Debug/Pet.app/Contents/MacOS/Pet
$P --check-fight 24                                          # about two minutes, everything
$P --check-fight 4 --part joints,solid,motion,flights,floor  # a few seconds
$P --solid --figure ninja --table ninja.csv                  # every clip of the pet: overlaps and jolts, before and after
$P --sweep 12 --seed 3 --picture any.png                     # kicks: the sole should be off by 0, and no foot in the floor
$P --fight-pilot host --a jackie --code HX4KM                # an online duel on the real screen, together with the next one
$P --fight-pilot join --a michelle --code HX4KM
```

Run `--check-fight`, `--solid` and `--sweep` after every change to `SolidBodies`, because the fight and the pet share it: what helps one has
broken the other before.
