#!/bin/zsh
# Films a fight between two computer players without showing anything, and lists what happened with the frame it happened in.
#
#     Tools/judge/film.sh <name> <fighter> <fighter> [seed] [skill] [seconds] [--plain]
#     Tools/judge/film.sh first kachujin michelle 5 hard 18
#
# Fighters: jackie, michelle, aj, ninja, kachujin, copzombie. Skills: easy, normal, hard, expert. --plain leaves the apps out.
# The same numbers make the same fight, so a change can be compared with the film from before it. Needs ffmpeg for the sound.
cd "$(dirname "$0")/../.." || exit 1
name=${1:?name} a=${2:?fighter} b=${3:?fighter} seed=${4:-5} skill=${5:-hard} seconds=${6:-18}
mkdir -p build/films
build/judge/Build/Products/Debug/Pet.app/Contents/MacOS/Pet --fight-film build/films/$name.mp4 --a $a --b $b --seed $seed --skill $skill --seconds $seconds ${@:7} > /dev/null 2>&1
[[ -f build/films/$name.txt ]] || { echo "no film. Run Tools/judge/build.sh first."; exit 1; }
# Picture and sound together.
if [[ -f build/films/$name.wav ]] && ffmpeg -v error -y -i build/films/$name.mp4 -i build/films/$name.wav -c:v copy -tag:v hvc1 -c:a aac -b:a 192k build/films/$name-both.mp4; then
    mv build/films/$name-both.mp4 build/films/$name.mp4
fi
echo "build/films/$name.mp4"
grep -E "	[01]	(hit|blocked|bodyFall|appPower|macPower|lands|call)" build/films/$name.txt | awk -F'\t' '{print "frame "$1", "($2==0?"left":"right")": "$3}' \
    | sed -E 's/Pet\.[A-Za-z.]*\.//g; s/force: ([0-9.]{1,4})[0-9]*/force \1/; s/isLeg: true/leg/; s/isLeg: false/arm/; s/, isCounter: true/, counter/; s/, isCounter: false//; s/speed: [0-9.]*//'
