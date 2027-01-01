#!/usr/bin/env python3
"""Lays moments of a film from film.sh side by side, always with the fighters in the middle.

    Tools/judge/strip.py <name> <first frame> <frames between two pictures> <how many> [--columns 6] [--width 430] [--crop 1500] [--who 0]

Writes build/films/<name>-<first frame>.png. A film has 60 frames a second. Use steps of 5 to 8 for a blow and its answer, 2 or 3 to
see whether bodies touch the right way, and 30 for the flow of a whole round. A small --crop is a closer look, and --who 0 or 1 keeps
one fighter in the middle. Needs ffmpeg.
"""
import argparse, os, re, subprocess

parser = argparse.ArgumentParser()
parser.add_argument('name')
for number in ('first', 'step', 'count'): parser.add_argument(number, type=int)
parser.add_argument('--columns', type=int, default=6)
parser.add_argument('--width', type=int, default=430)
parser.add_argument('--crop', type=int, default=1500)
parser.add_argument('--who', type=int, choices=(0, 1))
ask = parser.parse_args()

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
film, wide, high = f'build/films/{ask.name}', 2940, 1120
places = {}
for line in open(film + '.txt'):
    parts = line.rstrip('\n').split('\t')
    found = re.search(r' at (-?\d+) (-?\d+)$', parts[2]) if len(parts) > 2 and parts[1] == '-' else None
    if found: places[int(parts[0])] = (int(found[1]), int(found[2]))
known, last = sorted(places), max(places)
crop = min(ask.crop, wide)
tall = min(int(crop * 0.62), high)
inputs, steps, frames = [], [], [f for f in range(ask.first, ask.first + ask.step * ask.count, ask.step) if f <= last]
for n, frame in enumerate(frames):
    spots = places[max([k for k in known if k <= frame] or known[:1])]
    middle = sum(spots) // 2 if ask.who is None else spots[ask.who]
    left = min(max(middle - crop // 2, 0), wide - crop)
    inputs += ['-ss', f'{frame / 60:.4f}', '-i', film + '.mp4']
    steps.append(f'[{n}:v]trim=end_frame=1,crop={crop}:{tall}:{left}:{high - tall},scale={ask.width}:-2,pad=iw+4:ih+4:2:2:black[v{n}]')
row = round(ask.width * tall / crop / 2) * 2 + 4
layout = '|'.join(f'{n % ask.columns * (ask.width + 4)}_{n // ask.columns * row}' for n in range(len(frames)))
join = f'xstack=inputs={len(frames)}:layout={layout}:fill=black' if len(frames) > 1 else 'null'
out = f'{film}-{ask.first}.png'
subprocess.run(['ffmpeg', '-v', 'error', '-y', *inputs, '-filter_complex', ';'.join(steps) + ';' + ''.join(f'[v{n}]' for n in range(len(frames))) + join + '[o]', '-map', '[o]', '-frames:v', '1', out], check=True)
print(out, 'frames', frames[0], 'to', frames[-1])
