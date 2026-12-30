# Pet

A 3D character that lives on your Mac desktop. This is a fresh start built from the 3D parts of
`mac-pet`: the character, its animations, movement and window climbing. No AI, voice or
automation code came across.

## Run

Open `Pet.xcodeproj` in Xcode and press Run. The pet appears on the main display and follows the
pointer. Use the dancer icon in the menu bar to show, hide, wave, dance, sit or climb.

## Layout

- `Pet/App`: app start-up, the transparent overlay window and the menu.
- `Pet/Body`: the character, movement, climbing and animation mixing. `PetActions` is the list of
  things the pet can be told to do.
- `Pet/World`: reads the windows, displays and Spaces around the pet. It uses private macOS calls.
- `Pet/Assets.scnassets`: the character model, textures, animation clips and landing sound. This
  folder is not in the repository, see below.

## Character files

The character and animations come from [Mixamo](https://www.mixamo.com), whose terms do not allow
sharing the raw files, so `Pet/Assets.scnassets` is kept out of git. The app builds without it but
shows no character. File names and locations are listed in `Pet/Body/PetConfig.swift` and
`Pet/Body/PetActions.swift`.

## Checking a change

In a debug build, `Pet.app/Contents/MacOS/Pet --snapshots <folder>` plays a short script, saves an
image after each step and quits.

## Known limits

- The pet stays on one display and does not run between Spaces.
- Moving the pointer interrupts a dance, because the pet follows the pointer.
- A dance always moves the pet to the floor first.
