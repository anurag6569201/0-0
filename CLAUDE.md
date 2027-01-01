# Pet

A 3D character on the Mac desktop, and Dock Fight, a fighting game that uses the same characters. Swift, SceneKit and SwiftUI,
macOS 26, one Xcode project. The [README](README.md) says what is where, and [docs/](docs) why it is the way it is.

## Quality comes first

- Realistic and professional. No cartoon effects. Human limits, real gravity, and damage that lasts.
- Nothing slides, jumps, hangs in the air or passes through something else. Nothing holds up the picture.
- Every character keeps their own body and their own way of moving.
- A fight is character against character, and both sides are exactly equal.
- Judge movement in motion. A change to how something looks, moves or sounds is not finished before the `judge-fight` skill has been
  through it, because green checks have missed flaws here that anybody could see on film.

## Building and checking

```bash
Tools/judge/build.sh                                   # fast build with all development options, into build/judge
build/judge/Build/Products/Debug/Pet.app/Contents/MacOS/Pet --check-fight 24
```

- `--check-fight` takes about a minute. `--part look,balance` runs only some of it, and `--why` says where a number comes from.
- `--check-world`, `--sweep` and `--solid` check the pet itself, `--fight-pilot` plays every mode on the real screen. See the README.
- New files below `Pet/` belong to the app by themselves. The project file does not have to be changed.
- The default isolation is the main actor. What a match is made of is `nonisolated`, so that it can run anywhere.
- A `Match` must do the same with the same buttons everywhere: no clock, no `random`, and nothing that only one of two Macs knows. Use
  `Dice` with a seed. What is only for the eye belongs in `Stage`.

## Rules

- Never commit anything under `Pet/Assets.scnassets`. Mixamo does not allow sharing its files, and this repository is public.
- Commit and push only when asked to. Ask before adding a license.
- Pictures of somebody's windows are never saved or sent, and file, message and document names never show up in a fight.
- Checks never take the keyboard, the mouse or the focus.
- Sounds and other things from the internet need a clear licence and a line in `ThirdPartyNotices`.
- Write docs, comments and replies in plain, short words.
