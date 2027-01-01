"""Makes the sounds of a fight out of recorded ones.

    python3 Tools/sounds/make.py <folder with the unpacked sound packs>

Writes Pet/Fight/Sounds. All of it comes from packs anybody may use for anything (Creative Commons Zero):

    37 hits/punches     https://opengameart.org/content/37-hitspunches
    Swishes             https://opengameart.org/content/swishes-sound-pack
    Impact Sounds       https://kenney.nl/assets/impact-sounds
    RPG Audio           https://kenney.nl/assets/rpg-audio
    Voiceover: Fighter  https://kenney.nl/assets/voiceover-pack-fighter

Every sound starts at the moment of the impact, so it is heard when it is seen. Needs ffmpeg and numpy. Run it from the top
of the repository.
"""
import glob, os, shutil, subprocess, sys
import numpy as np

RATE = 44100
packs, out = sys.argv[1], 'Pet/Fight/Sounds'
files = {os.path.basename(f).split('.')[0]: f for f in glob.glob(packs + '/**/*.*', recursive=True) if f.endswith(('.ogg', '.wav', '.flac'))}


def read(name):
    raw = subprocess.run(['ffmpeg', '-v', 'error', '-i', files[name], '-ac', '1', '-ar', str(RATE), '-f', 'f32le', '-'], capture_output=True, check=True).stdout
    x = np.frombuffer(raw, np.float32).astype(float)
    return x / max(abs(x).max(), 1e-9)


def power(x, ms):
    n = int(RATE * ms / 1000)
    return np.convolve(x * x, np.ones(n) / n, 'same')


def cut(x, before=5, length=400, keep=0.55):
    """From just before the impact. `keep` is the share of the length after which it fades away."""
    p = power(x, 4)
    rise = np.maximum(p[int(RATE * 0.006):] - p[:-int(RATE * 0.006)], 0)
    # The first moment that rises nearly as fast as the fastest one.
    hit = int(np.argmax(rise > rise.max() * 0.6)) + int(RATE * 0.003)
    x = x[max(hit - int(RATE * before / 1000), 0):][:int(RATE * length / 1000)].copy()
    edge = int(RATE * 0.0015)
    x[:edge] *= np.linspace(0, 1, edge)
    n, start = len(x), int(len(x) * keep)
    x[start:] *= np.cos(np.linspace(0, np.pi / 2, n - start)) ** 2
    return x


def whole(x, fade=12):
    """From the first sound to the last."""
    loud = np.nonzero(abs(x) > 0.02)[0]
    x = x[max(loud[0] - 200, 0):loud[-1] + 400].copy()
    n = min(int(RATE * fade / 1000), len(x) // 3)
    x[:n] *= np.linspace(0, 1, n)
    x[-n:] *= np.linspace(1, 0, n)
    return x


def pitch(x, factor):
    return np.interp(np.arange(0, len(x) - 1, factor), np.arange(len(x)), x)


def tone(x, low=None, high=None):
    """Only what lies between `low` and `high`, in hertz, with soft edges."""
    f = np.fft.rfftfreq(len(x) * 2, 1 / RATE)
    g = np.ones(len(f))
    if low: g *= 1 / np.sqrt(1 + (low / np.maximum(f, 1)) ** 4)
    if high: g *= 1 / np.sqrt(1 + (f / high) ** 4)
    return np.fft.irfft(np.fft.rfft(x, len(x) * 2) * g)[:len(x)]


def mix(*layers):
    """Layers are (sound, how much of it, milliseconds later)."""
    n = max(len(x) + int(RATE * late / 1000) for x, _, late in layers)
    total = np.zeros(n)
    for x, much, late in layers:
        at = int(RATE * late / 1000)
        total[at:at + len(x)] += x * much
    return total


def level(x, loud):
    """Brings the loudest 50 ms to a given strength. Ears count what is very deep for less."""
    x = tone(x, low=38)
    heard = tone(x, low=110)
    x = x * loud / np.sqrt(power(heard, 50).max())
    return np.where(abs(x) > 0.7, np.sign(x) * (0.7 + 0.28 * np.tanh((abs(x) - 0.7) / 0.28)), x)


def write(name, x):
    path = f'{out}/fight-{name}.flac'
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'f32le', '-ar', str(RATE), '-ac', '1', '-i', '-', '-sample_fmt', 's16', '-compression_level', '12', path],
                   input=x.astype(np.float32).tobytes(), check=True)


shutil.rmtree(out, ignore_errors=True)
os.makedirs(out)
k = lambda kind, n: read(f'{kind}_{n % 5:03d}')
hit = lambda n: read(f'hit{n:02d}')

# A fist on a body: short and dry. The harder it is, the more of the body is heard.
for i, (n, p) in enumerate([(28, 1.1), (29, 1.06), (27, 1.12), (32, 1.1), (10, 1.12)]):
    write(f'punch-light-{i + 1}', level(mix((cut(pitch(hit(n), p), length=190), 1, 0), (cut(k('impactGeneric_light', i)), 0.25, 0)), 0.13))
for i, (n, p) in enumerate([(26, 1.03), (30, 1.02), (31, 1), (17, 1.04), (12, 1), (23, 1)]):
    write(f'punch-{i + 1}', level(mix((cut(pitch(hit(n), p), length=290), 1, 0), (cut(k('impactPunch_medium', i)), 0.3, 0)), 0.18))
for i, (n, p) in enumerate([(9, 1), (11, 0.95), (14, 0.92), (2, 1), (31, 0.88)]):
    write(f'punch-hard-{i + 1}', level(mix((cut(pitch(hit(n), p), length=400), 1, 0), (cut(k('impactPunch_heavy', i)), 0.5, 2), (cut(k('impactSoft_medium', i)), 0.4, 3)), 0.24))

# A shin or a foot: broader and deeper.
for i, (n, p) in enumerate([(17, 0.88), (26, 0.85), (30, 0.86), (14, 0.84), (12, 0.84), (18, 0.9)]):
    write(f'kick-{i + 1}', level(mix((cut(pitch(hit(n), p), length=360), 1, 0), (cut(k('impactPunch_heavy', i)), 0.5, 2)), 0.21))
for i, (n, p) in enumerate([(2, 0.92), (7, 0.94), (8, 0.9), (24, 0.95), (33, 0.97)]):
    write(f'kick-hard-{i + 1}', level(mix((cut(pitch(hit(n), p), length=470), 1, 0), (cut(k('impactSoft_heavy', i)), 0.75, 3), (cut(k('impactPunch_heavy', i + 2)), 0.35, 1)), 0.28))

# On the arms: no smack, only weight and sleeves.
for i in range(5):
    sleeve = tone(whole(read(f'cloth{i % 3 + 1}')), low=500)
    write(f'block-{i + 1}', level(mix((cut(k('impactPunch_medium', i)), 1, 0), (sleeve, 0.35, 8)), 0.11))
    write(f'block-hard-{i + 1}', level(tone(mix((cut(pitch(k('impactPunch_heavy', i), 0.96)), 1, 0), (cut(k('impactPunch_medium', i + 2)), 0.5, 3), (sleeve, 0.3, 10)), low=90), 0.17))

# A body on the floor: the back first, then the legs, with the clothes in between.
for i, (n, late) in enumerate([(7, 105), (5, 135), (8, 90), (33, 120)]):
    back = mix((tone(cut(pitch(hit(n), 0.72), length=420), high=1100), 0.8, 0), (cut(pitch(k('impactSoft_heavy', i), 0.9)), 1, 0))
    legs = mix((tone(cut(k('impactPunch_heavy', i + 1)), high=900), 1, 0), (cut(k('footstep_carpet', i)), 0.5, 22))
    write(f'fall-{i + 1}', level(mix((back, 1, 0), (legs, 0.42, late), (tone(whole(read(f'cloth{i % 3 + 1}')), low=300), 0.3, 30)), 0.2))

# A shoe on a hard floor: the heel, and a little of the sole that follows.
for i in range(10):
    sole = tone(whole(pitch(read(f'footstep{i:02d}'), 1.1))[:int(RATE * 0.13)], low=250)
    sole *= np.linspace(1, 0, len(sole)) ** 1.5
    write(f'step-{i + 1}', level(mix((cut(pitch(k('footstep_concrete', i), 0.9 + 0.03 * (i % 6)), before=1), 1, 0), (cut(k('footstep_carpet', i * 2 + 1), before=1), 0.5, 4), (sole, 0.55, 3)), 0.034))


def air(seconds, top, seed):
    """Air that something fast goes through: noise that gets louder and higher, and fades again. That is all it is."""
    n, dice = int(RATE * seconds), np.random.default_rng(seed)
    t, x = np.linspace(0, 1, n), dice.normal(size=n)
    rush = np.sin(np.pi * t ** 1.35) ** 1.7
    bands = [(tone(x, low=c * 0.75, high=c * 1.35), c) for c in top * np.array([0.35, 0.6, 1, 1.6])]
    now = top * (0.35 + 0.9 * rush)
    return sum(b / np.sqrt((b * b).mean()) * np.exp(-(np.log2(now / c)) ** 2 * 0.9) for b, c in bands) * rush


# Air, and the sleeve or the trouser leg in it.
for i, c in enumerate([2, 4, 3, 2, 1, 3]):
    sleeve = tone(whole(read(f'cloth{c}'))[:int(RATE * 0.19)], low=700)
    write(f'swing-{i + 1}', level(mix((air(0.17 + 0.012 * i, 1350 + 90 * i, i), 1, 0), (sleeve / abs(sleeve).max(), 0.8, 12)), 0.034))
for i, c in enumerate([2, 1, 3, 2, 1, 3]):
    leg = tone(whole(read(f'cloth{c}'))[:int(RATE * 0.26)], low=450)
    write(f'swing-hard-{i + 1}', level(mix((air(0.25 + 0.014 * i, 900 + 60 * i, 20 + i), 1, 0), (leg / abs(leg).max(), 1, 20)), 0.056))

# Things.
for i in range(5):
    write(f'wood-{i + 1}', level(mix((cut(k('impactWood_medium', i), before=1), 1, 0), (cut(k('impactPlank_medium', i + 1), before=1), 0.5, 0)), 0.11))
for i in range(3):
    write(f'page-{i + 1}', level(mix((cut(pitch(read(f'bookPlace{i + 1}'), 0.72), before=14, length=300), 1, 0), (cut(k('impactSoft_medium', i)), 0.35, 12)), 0.13))

# Somebody who calls the rounds.
for name, line in [('round-1', 'round_1'), ('round-2', 'round_2'), ('round-3', 'round_3'), ('round-4', 'round_4'), ('round-5', 'round_5'), ('round-final', 'final_round'),
                   ('fight', 'fight'), ('time', 'time'), ('draw', "it's_a_tie"), ('winner', 'winner')]:
    write(f'call-{name}', level(whole(read(line)), 0.14))
print(len(os.listdir(out)), 'sounds,', sum(os.path.getsize(f'{out}/{f}') for f in os.listdir(out)) // 1000, 'kB')
