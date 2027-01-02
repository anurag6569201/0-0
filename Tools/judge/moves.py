#!/usr/bin/env python3
"""Lists in which frames of a film from film.sh somebody runs, jumps, slips, or goes round the other one.

    Tools/judge/moves.py <name> [...]

L is the fighter on the left. Use the numbers with strip.py.
"""
import re, sys

for name in sys.argv[1:]:
    last, found = ['', ''], []
    for line in open(f'build/films/{name}.txt'):
        parts = line.rstrip('\n').split('\t')
        if len(parts) < 3 or parts[1] != '-': continue
        for i, one in enumerate(parts[2].split(' | ')[:2]):
            what = re.match(r'[A-Za-z]+', one)[0]
            if what != last[i] and re.search('run|jump|slip|circl|step|stopp|flying', what): found.append(f'{"LR"[i]} {what} {parts[0]}')
            last[i] = what
    print(name, ', '.join(found))
