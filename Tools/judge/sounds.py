"""Shows sounds to somebody who cannot listen: how loud they are, and pictures of them, old above new.

    Pet --fightlab sounds --into build/sounds
    uv run --no-project --with numpy --with pillow python Tools/judge/sounds.py build/sounds [punch hardKick ...]

Writes sounds.png into the folder. Time runs to the right, 0.6 seconds, and pitch upwards, from 60 Hz to 16 kHz. A real blow is a
wall on the left that frays out. A bright straight line is a hum or a ring, and that is how made-up sounds give themselves away.
Needs ffmpeg, numpy and Pillow.
"""
import glob, os, subprocess, sys
import numpy as np
from PIL import Image, ImageDraw

RATE, W, H = 44100, 300, 190
folder, wanted = sys.argv[1], sys.argv[2:]


def read(path):
    raw = subprocess.run(['ffmpeg', '-v', 'error', '-i', path, '-ac', '1', '-ar', str(RATE), '-f', 'f32le', '-'], capture_output=True, check=True).stdout
    return np.frombuffer(raw, np.float32).astype(float)


def loud(x):
    """The loudest 50 ms, without what is too deep to be heard well."""
    f = np.fft.rfftfreq(len(x) * 2, 1 / RATE)
    y = np.fft.irfft(np.fft.rfft(x, len(x) * 2) / np.sqrt(1 + (110 / np.maximum(f, 1)) ** 4))[:len(x)]
    n = RATE // 20
    return np.sqrt(np.convolve(y * y, np.ones(n) / n, 'same').max())


def picture(x):
    x, pitches, image = np.pad(x, (1024, int(0.62 * RATE))), np.geomspace(60, 16000, H), np.zeros((H, W))
    for t in range(W):
        part = x[int(t / W * 0.6 * RATE):][:2048] * np.hanning(2048)
        image[:, t] = np.interp(pitches, np.fft.rfftfreq(2048, 1 / RATE), abs(np.fft.rfft(part)) / 512)
    bright = np.clip((20 * np.log10(image + 1e-9) + 78) / 62, 0, 1)[::-1]
    return Image.fromarray((np.stack([np.clip(bright * 2, 0, 1), np.clip(bright * 2 - 0.7, 0, 1), np.clip(bright * 2 - 1.6, 0, 1)], 2) * 255).astype('uint8'))


names = wanted or sorted({os.path.basename(f).rsplit('-', 1)[0] for f in glob.glob(folder + '/*-made.wav')})
sheet = Image.new('RGB', (min(len(names), 8) * (W + 8), (len(names) + 7) // 8 * 2 * (H + 26)), 'white')
draw = ImageDraw.Draw(sheet)
for n, name in enumerate(names):
    for row, kind in enumerate(['made', 'heard']):
        path = f'{folder}/{name}-{kind}.wav'
        if not os.path.exists(path): continue
        x, at = read(path), (n % 8 * (W + 8), (n // 8 * 2 + row) * (H + 26))
        sheet.paste(picture(x), (at[0], at[1] + 20))
        draw.text((at[0] + 4, at[1] + 4), f'{name}, {"made up" if kind == "made" else "as heard"}', fill='black')
        print(f'{name:12s} {"made up " if kind == "made" else "as heard"}  loud {loud(x):.3f}  peak {abs(x).max():.2f}  {len(x) / RATE * 1000:5.0f} ms')
sheet.save(folder + '/sounds.png')
print(folder + '/sounds.png')
