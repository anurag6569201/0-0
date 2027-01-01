# The idea

Pet is a 3D character that lives on your Mac desktop and treats your real windows and apps as its world. It starts
as one funny, believable trick, kicking your window to pieces, and grows into **Dock Fight**, a fighting game where
your own apps are your powers.

- [Dock Fight](dock-fight.md): the full game idea
- [Powers and bosses](powers.md): what every power does, and ideas for more
- [The Mac as a toolbox](mac-tools.md): how fighters pick up and use things on your Mac
- [Draw it, then use it](draw-and-use.md): draw a weapon and fight with it
- [Inspiration](inspiration.md): ideas from Animator vs. Animation, and what we took from it
- [Recordings](fight-recordings.md): the movements to fetch from Mixamo, and how to change a move
- [Roadmap](roadmap.md): what exists, what comes next, and when each step is done

Points marked **Proposed** are suggestions that have not been decided yet.

## Why people would want it

- **You get it in two seconds.** A character runs up and kicks your window, and it shatters. Nothing to explain.
- **It is personal.** It happens to your desktop, and in Dock Fight your own apps decide how you fight.
- **It makes clips.** Every kick or fight is something to post.
- **Friends bring friends.** To fight someone online, they need the app too.

## The two stages

1. **The kick.** One character, your windows, realistic physics. This is the hook, and most of it is built.
2. **Dock Fight.** Two characters, app powers, several game modes, and friends on the same network. Built, and now to be
   played and tuned.

## What it has to feel like

- **Realistic and professional.** No hearts, stars, speech bubbles or other cartoon effects.
- **Human limits.** Real gravity, believable jumps, and speed that builds up and fades.
- **Damage lasts.** A broken window stays broken for a while and does not float back into place.
- **Smooth.** No lag, sliding feet or sudden jerks.
- **Solid bodies.** Arms and legs do not pass through the body.
- **Distinct characters.** Everyone keeps their own original body, on one shared skeleton. In a fight everyone has a style.

Judge every move in motion, never from still pictures.

## Your Mac stays safe

- Nobody loses work. A kicked window comes back unharmed from the Dock.
- Pictures of windows are used only to draw the break. They are not saved or sent anywhere.
- Powers use an app's icon and never touch the app itself. Force Quit is only pretend.

## Not part of this

- **Mouse pointer against character.** Not an equal fight. Fights are character against character.
- **AI agents and assistants.** Set aside for now. A computer opponent is ordinary game logic.
- **Grabbing and throwing the character or windows.** Tried and removed. Throwing app *icons* in a fight is a
  separate idea and still in.
- **Climbing or hanging on the rope to reach a window.** The character pulls it down from the ground.

## Sharing and money

- **Clips.** The end of every fight can be saved as a short film with the game's name in the corner. It has a plain
  background, so nothing private is in it. **Proposed:** the same for a window kick.
- **Proposed: paid extras.** Outfits and characters could be sold. They should change looks, not strength.

## Limits to remember

- Character and animation files come from Mixamo and may not be shared as raw files. They stay out of this public repository.
- Kicking needs the Accessibility permission. Showing the window's real contents as it breaks needs Screen Recording.
- Switching between Desktops relies on private macOS calls, which an update can break. They are also a likely
  problem for the Mac App Store, so check this before choosing how to release.
