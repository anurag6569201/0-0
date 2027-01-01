# Pet

A 3D character that lives on your Mac desktop. This is a fresh start built from the 3D parts of
`mac-pet`: the character, its animations, movement and window climbing. No AI, voice or
automation code came across.

## Run

The character and animation assets are not included in this repository. The app builds without them but shows no character; see [Character files](#character-files).

Open `Pet.xcodeproj` in Xcode and press Run. With the assets in place, the pet appears on the display under the pointer and follows it
across connected displays. Use the dancer icon in the menu bar to show, hide, dress, kick, wave, dance, sit or climb.

Each display has its own row of Mission Control Spaces, including full-screen apps. Switch Desktops and
the pet runs across that row from wherever it was. Switch back mid-run and it slows down and turns around.

Moving the pointer between displays sends the pet through their shared edge in the arrangement you set
in System Settings. It runs to the side, drops under gravity to a display below, or climbs to one above.
On longer routes it crosses the monitors in between. Each arrival uses the Space visible on that display.

**Kick the Front Window** makes the pet run up and kick the front window. The window breaks like glass
where the foot lands, crashes to the floor, lies there in pieces for eight seconds and drops into the
Dock as an ordinary minimized window. Click it there to get it back exactly where it was, unharmed. If
you quit while a window is still lying there, it goes straight back instead.

Everything uses real units: at the pet's size, 175 points are one metre. Gravity is 9.81 m/s² and the
pet can raise its hips 0.9 m at most. When a window is too high for that, it throws a hook onto the
window and hauls it down with both feet on the ground. When it stands on top of the window, it jumps
and stamps it to pieces.

**Character** in the menu changes who the pet is. They all share the same moves, and everyone has outfits of
their own.

**Outfit** in the menu changes the pet's clothes. **Open Wardrobe…** shows them all, and has a page to put
your own outfit together: colours, patterns, goggles, pouch, a longer top and leggings. Headphones, sunglasses, a scarf and a backpack go on
top of any outfit.

**Dock Fight…** opens a fighting game on your desktop: two characters, your apps as weapons, and weapons you draw
yourself. Play against the computer, with two people on one Mac, through an arcade with bosses, against somebody's
ghost, or against a friend on the same network. Hold back to guard, and use `W A S D` with `F G R T`, the arrows with
`J K U I`, or a controller. [How it works](docs/dock-fight.md)

The sounds of the kick are made by the app itself. Those of a fight are recorded, see `ThirdPartyNotices`. Turn them off with
**Sound** in the menu.

The kick needs two permissions in System Settings:

- **Accessibility**, to move other apps' windows. Required.
- **Screen Recording**, so the window breaks with its real contents. macOS cannot tilt another app's
  window, so a picture of it breaks instead. Without this permission it is a plain drawing with the
  app's icon. Nothing is saved or sent anywhere.

A fight needs neither of them. macOS asks for **Local Network** the first time you open or join a room for a friend.

## Layout

- `Pet/App`: app start-up, the transparent overlay window and the menu.
- `Pet/Body`: the character, movement, climbing and animation mixing. `PetActions` is the list of
  things the pet can be told to do.
  `FootPlanter` keeps the feet where they are put down, and `PetLighting` lights the pet and its shadow.
- `Pet/Characters`: the characters and their outfits, on one shared skeleton. `Tools/characters` prepares a
  downloaded Mixamo character for it: `fit.py` first, then `garments.py`, then `solid.py`, which
  measures how thick the body is for a fight. `Flesh` measures the real skin,
  and `SolidBodies` keeps every arm, leg and head out of it, in a fight and, through `PetSolid`, on the desktop. A character without a `body.dat`
  is shown as a dressed-up version of the first one.
- `Pet/Wardrobe`: the outfits, painting them on to the character's texture, and the wardrobe window.
  `Tools/garments/garments.py` makes the map of the garments from the character's own files.
- `Pet/Kick`: planning the kick or the throw, breaking glass, window and rope physics, sounds, and
  moving other apps' windows.
- `Pet/Fight`: Dock Fight. It is independent of the pet, apart from the characters and sounds.
  - `Core`: the rules. A `Match` is a plain value that moves on one sixtieth of a second at a time and does the same thing
    with the same buttons everywhere, so it can be tested without showing it and played on two Macs (`Duel`).
  - `Motion`: turns recordings into movement, keeps feet on the floor, and lets bodies fall.
  - `Stage`: draws a match, plays its sounds and reads the keys.
  - `Menu`: the lobby and everything around a fight. `FightGame` runs it, and `FightLink` is the line to a friend.
- `Tools/judge`: for looking at a fight as strictly as a stranger would. `Tools/sounds` puts the sounds of a fight together from
  recorded ones.
- `Pet/World`: reads the windows, displays and Spaces around the pet. It uses private macOS calls.
- `Pet/Assets.scnassets`: the character model, textures, animation clips and landing sound. This
  folder is not in the repository, see below.

## Character files

The character and animations come from [Mixamo](https://www.mixamo.com), whose terms do not allow
sharing the raw files, so `Pet/Assets.scnassets` is kept out of git. The app builds without it but
shows no character. File names and locations are listed in `Pet/Body/PetConfig.swift` and
`Pet/Body/PetActions.swift`, and the recordings for the fight in [docs/fight-recordings.md](docs/fight-recordings.md).
Two textures are made from the Mixamo ones: `diffuse-clean.png` is
`diffuse.png` without its painted-in shadows, and `roughness.png` is `glossiness.png` inverted.

## Checking a change

`Tests/KickCheck.swift` checks the kick and `Tests/WorldCheck.swift` checks display layouts, routing and
Space reordering. Each file starts with its standalone command.

Run a debug build with `Pet.app/Contents/MacOS/Pet` and one of these options.

- `--check-world` runs the character through simulated Desktop switches, reversals, falls and climbs
  without moving your pointer or switching your actual Desktops.
- `--sweep 40 --picture window.png` kicks 40 random windows in a few seconds without showing anything,
  and reports feet that slide or miss, sudden jerks, and kicks that never end.
- `--solid --figure ninja` plays every clip of a character and measures on the real skin how often something is inside the body, as it was
  animated and as it is drawn.
- `--check-fight` plays several hundred rounds without showing them. It checks that blows reach, bodies stay out of each other,
  joints only go as far as human ones, gravity is real,
  falls end on the floor, nobody is too strong, both sides are equal, every power works, and two Macs on a slow line see the same
  fight. Build with `Tools/judge/build.sh`, then it takes about a minute. `--check-fight 24` plays more rounds, for when a fighter has
  been changed, `--part look,balance` runs only some of the checks, and `--why` says where a number comes from.
- `--fight-film fight.mp4 --a jackie --b ninja --seed 5` films a fight between two computer players without showing anything, and lists
  what happened in which frame. `Tools/judge` has scripts for it that lay the moments of a film side by side.
- `--fight-pilot solo --into <folder>` plays the whole game on the real screen with key presses of its own, from the lobby to the
  result, and saves pictures. Your keyboard and mouse stay free, and nothing is kept. There is one for every mode:
  `solo`, `together`, `arcade`, `boss`, `training`, `ghost`, `watch`, `pet`, and `host` and `join` at the same time.
- `--film <folder> --scene push --picture window.png` saves every frame of one kick, also without
  showing anything. Add `--gpu` to measure the graphics card instead.
- `--snapshots <folder>` plays a short script on the real screen and saves an image after each step.

## Known limits

- Animated Desktop traversal depends on private macOS Space information. If it is unavailable, the
  pet uses one shared overlay per active display.
- A dance always moves the pet to the floor first.
- Playing with a friend works on the same network only, and has not been tried between two different Macs yet.
