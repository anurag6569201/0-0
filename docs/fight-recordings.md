# Recordings for the fight

[Dock Fight](dock-fight.md) moves with recordings from [Mixamo](https://www.mixamo.com). They may not be shared as
files, so they are not in this repository. This is the list to fetch them again.

1. Sign in to Mixamo and choose **Jackie** as the character.
2. Search for the description in the table and pick the one that matches it exactly.
3. Download as **Collada (.dae)**, **without skin**, 30 frames per second.
4. Save it in `Pet/Assets.scnassets/fight/` under the name in the table.

The game also runs while some of these are missing. Something simpler stands in for them.

## On guard and moving

| File | Description on Mixamo |
|---|---|
| `guard-idle.dae` | Fighting Idle |
| `boxer-idle.dae` | Bouncing Boxing Idle |
| `mma-idle.dae` | Mma Idle |
| `ninja-idle.dae` | Female Ninja Idle Var. 1 |
| `zombie-idle.dae` | Zombie Alert Idle |
| `long-step-ahead.dae` | Long Boxing Step Forward |
| `long-step-back.dae` | Long Boxing Step Backward |
| `long-step-left.dae` | Long Left Boxing Side Step |
| `long-step-right.dae` | Long Right Boxing Side Step |
| `run.dae` | Running Forward Quickly, the second of two |
| `run-stop.dae` | Fast Stop From Full Run |
| `jump.dae` | Jumping In Place, the one called Jump with the blue figure |
| `jump-heavy.dae` | Jumping And Landing In Place, called Unarmed Jump |
| `jump-ahead.dae` | Jumping Forward, called Forward Jump |
| `jump-back.dae` | Jumping While Walking Backwards |
| `slip-ahead.dae` | Boxing Dodge Advance |
| `slip-back.dae` | Boxing Dodge Retreat |
| `block-high.dae` | High Center Block |
| `block-low.dae` | Low Center Block |

## Hands

| File | Description on Mixamo |
|---|---|
| `jab.dae` | Boxing Leading Hand Jab, with **Guard** and **Target** at 100 |
| `cross.dae` | Back Hand Cross, with **Guard** and **Target** at 100 |
| `cross-punch.dae` | A Cross Punch |
| `hook.dae` | Boxing Lead Hand Hook |
| `rear-hook.dae` | Boxing Back Hand Hook |
| `elbow.dae` | Illegal Elbow To The Head |
| `zombie-swipe.dae` | Zombie Swipe Attack |
| `zombie-slam.dae` | Zombie Overhead Two-Hand Attack |

## Legs

| File | Description on Mixamo |
|---|---|
| `low-kick.dae` | Mma Low Kick |
| `mid-kick.dae` | Mma Medium Kick |
| `high-kick.dae` | Mma High Kick |
| `side-kick.dae` | Mma Side Kick |
| `spinning-back-kick.dae` | Mma Spinning Back Kick |
| `roundhouse.dae` | Mma Roundhouse Kick |
| `knee.dae` | Muay Thai Illegal Knee |
| `thrust-kick.dae` | Male Thrust Kick With The Rear Foot |
| `zombie-kick.dae` | Zombie Thrust Kick With Rear Foot |
| `stomp.dae` | Hard Floor Stomp |

Walking round the other one uses the two strafe walks from the Free Test Pack, with the arms on guard.

The leap through a broken edge is the jump the pet uses, `transition/jump-over.dae`.

## Being hit and getting up

| File | Description on Mixamo |
|---|---|
| `hit-head-light-left.dae` | Receiving A Light Hit From A Left Punch |
| `hit-head-light-right.dae` | Receiving A Light Hit From A Right Punch |
| `hit-head-light.dae` | Receiving A Light Hit From A Straight Punch |
| `hit-head-medium-left.dae` | Receiving A Medium Hit From A Left Punch |
| `hit-head-medium-right.dae` | Receiving A Medium Hit From A Right Punch |
| `hit-head-medium.dae` | Receiving A Medium Hit From A Straight Punch |
| `hit-head-heavy-left.dae` | Receiving A Big Hit From A Left Punch |
| `hit-head-heavy-right.dae` | Receiving A Big Hit From A Right Punch |
| `hit-head-heavy.dae` | Receiving A Big Hit From A Straight Punch |
| `hit-belly.dae` | Receiving A Hit In The Stomach |
| `hit-belly-heavy.dae` | Receiving A Big Hit In The Stomach |
| `hit-ribs.dae` | Receiving A Hit In The Ribs |
| `hit-ribs-heavy.dae` | Receiving A Big Hit In The Side |
| `zombie-flinch.dae` | Zombie Reaction Hit Flinches |
| `zombie-stumble.dae` | Zombie Reaction Hit Stumble Back |
| `get-up-from-back.dae` | Getting Up From Back |
| `get-up-from-front.dae` | Getting Up From Stomach |
| `kip-up.dae` | Kip Up |
| `zombie-get-up.dae` | Zombie Laying On Back To Standing Up |

## Going down

What knocks somebody down decides how they fall. Every body gets the fall fitted to its own build, so that whatever rests on the floor
really touches it. Only somebody who is hit again on the way down, or whose app is force quit, is left to physics.

| File | Description on Mixamo | When |
|---|---|---|
| `knockout-back.dae` | Knocked Out Falling To Back | a hit to the head |
| `knockout-front.dae` | Knocked Out Falling To Stomach | the last hit, when it comes round from the side |
| `fly-back.dae` | Dying Flying Backward | a hard kick, an uppercut, or any hit in the middle of a jump |
| `sweep-fall.dae` | Getting Feet Swept Out From Underneath And Falling | a sweep |
| `punch-down.dae` | Male Knocked Down From A Punch | a hit to the body, or something from above |
| `zombie-fall-back.dae` | Zombie Getting Hit And Falling Onto Back | the zombie, instead of the first |
| `zombie-fall-front.dae` | Zombie Getting Hit And Falling Forward | the zombie, instead of the second |

## With things in hand

| File | Description on Mixamo |
|---|---|
| `swing-down.dae` | Downward Attack With Axe |
| `swing-across.dae` | Left To Right Attack With Torch |
| `spin-across.dae` | Standing Melee Attack 360 High |
| `throw-object.dae` | Throwing An Object From A Standard Pose |
| `pick-up.dae` | Picking Up An Object |

## Before and after

| File | Description on Mixamo |
|---|---|
| `victory.dae` | Victory From A Boxing Win |
| `defeat.dae` | Defeat From A Boxing Loss |
| `taunt.dae` | Boxing Taunt |
| `bow.dae` | Quick Formal Bow |
| `scream.dae` | Zombie Screaming |

## Changing a move

`Pet/Fight/Motion/MotionSet.swift` says who uses which recording for what, and when a blow in it lands.
`Pet/Fight/Core/Blow.swift` has the speed, damage and reach of every blow, and `Style.swift` which blow is on which
buttons.

Two options of a debug build help with a new recording:

- `--clips <folder> --only hook` draws it as a row of pictures.
- `--fightlab peaks --only hook` prints when each hand, elbow, knee and foot is fastest and furthest out.

Run `--check-fight` afterwards. It tells you if the blow misses, feet slide, or a fighter has become too strong.
