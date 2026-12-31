# Pet

A 3D character that lives on your Mac desktop. This is a fresh start built from the 3D parts of
`mac-pet`: the character, its animations, movement and window climbing. No AI, voice or
automation code came across.

## Run

The character and animation assets are not included in this repository. The app builds without them but shows no character; see [Character files](#character-files).

Open Pet.xcodeproj in Xcode and press Run. With the assets in place, the pet appears on the main display and follows the pointer. Use the dancer icon in the menu bar to show, hide, dress, kick, wave, dance, sit or climb.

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

The sounds are made by the app itself. Turn them off with **Sound** in the menu.

The kick needs two permissions in System Settings:

- **Accessibility**, to move other apps' windows. Required.
- **Screen Recording**, so the window breaks with its real contents. macOS cannot tilt another app's
  window, so a picture of it breaks instead. Without this permission it is a plain drawing with the
  app's icon. Nothing is saved or sent anywhere.

## Layout

- `Pet/App`: app start-up, the transparent overlay window and the menu.
- `Pet/Body`: the character, movement, climbing and animation mixing. `PetActions` is the list of
  things the pet can be told to do.
  `FootPlanter` keeps the feet where they are put down, and `PetLighting` lights the pet and its shadow.
- `Pet/Characters`: the characters and their outfits, on one shared skeleton. `Tools/characters` prepares a
  downloaded Mixamo character for it: `fit.py` first, then `garments.py`, then `solid.py`, which
  measures how thick the body is so that `SolidBody` can keep arms and legs out of it. A character without a `body.dat`
  is shown as a dressed-up version of the first one.
- `Pet/Wardrobe`: the outfits, painting them on to the character's texture, and the wardrobe window.
  `Tools/garments/garments.py` makes the map of the garments from the character's own files.
- `Pet/Kick`: planning the kick or the throw, breaking glass, window and rope physics, sounds, and
  moving other apps' windows.
- `Pet/World`: reads the windows, displays and Spaces around the pet. It uses private macOS calls.
- `Pet/Assets.scnassets`: the character model, textures, animation clips and landing sound. This
  folder is not in the repository, see below.

## Character files

The character and animations come from [Mixamo](https://www.mixamo.com), whose terms do not allow
sharing the raw files, so `Pet/Assets.scnassets` is kept out of git. The app builds without it but
shows no character. File names and locations are listed in `Pet/Body/PetConfig.swift` and
`Pet/Body/PetActions.swift`. Two textures are made from the Mixamo ones: `diffuse-clean.png` is
`diffuse.png` without its painted-in shadows, and `roughness.png` is `glossiness.png` inverted.

## Checking a change

`Tests/KickCheck.swift` checks the kick without the app. The command is at the top of the file.

A debug build has three more ways to look at a change, run as `Pet.app/Contents/MacOS/Pet` with:

- `--sweep 40 --picture window.png` kicks 40 random windows in a few seconds without showing anything,
  and reports feet that slide or miss, sudden jerks, and kicks that never end.
- `--film <folder> --scene push --picture window.png` saves every frame of one kick, also without
  showing anything. Add `--gpu` to measure the graphics card instead.
- `--snapshots <folder>` plays a short script on the real screen and saves an image after each step.

## Known limits

- The pet stays on one display and does not run between Spaces.
- A dance always moves the pet to the floor first.
