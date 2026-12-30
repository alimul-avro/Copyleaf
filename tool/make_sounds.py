"""Makes the copy sounds in assets/sounds. They are original, and need only Python."""
import math
import random
import struct
import wave
from pathlib import Path

RATE = 44100


def note(freq, length, decay, start=0.0, partials=((1, 1.0),)):
    def at(t):
        t -= start
        if t < 0 or t > length:
            return 0.0
        attack = min(1, t / 0.003)
        return attack * sum(a * math.exp(-t * decay * m ** 0.7) * math.sin(2 * math.pi * freq * m * t) for m, a in partials)
    return at


def save(name, length, *parts):
    n = int(RATE * length)
    data = [sum(p(i / RATE) for p in parts) for i in range(n)]
    fade = int(RATE * 0.012)
    for i in range(fade):
        data[n - 1 - i] *= i / fade
    top = max(abs(x) for x in data)
    out = Path(__file__).parent.parent / 'assets' / 'sounds' / f'{name}.wav'
    with wave.open(str(out), 'wb') as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(b''.join(struct.pack('<h', round(x / top * 0.38 * 32767)) for x in data))


def pop(t):
    f0, f1, sweep = 320, 950, 0.07
    x = min(t, sweep)
    phase = f0 * x + (f1 - f0) * x * x / (2 * sweep) + f1 * max(0, t - sweep)
    return min(1, t / 0.004) * math.exp(-t * 32) * math.sin(2 * math.pi * phase)


def paper():
    r = random.Random(7)
    low = band = 0.0

    def at(t):
        nonlocal low, band
        x = r.uniform(-1, 1)
        k = 0.12 + 0.5 * min(1, t / 0.16)
        low += k * (x - low)
        band += 0.06 * (low - band)
        return (low - band) * math.sin(math.pi * min(1, t / 0.2)) ** 2
    return at


wood = ((1, 1.0), (3.9, 0.25), (9.2, 0.08))
bell = ((1, 1.0), (2.76, 0.4), (5.4, 0.18))
save('leaf', 0.36, note(783.99, 0.3, 16, 0, wood), note(1174.66, 0.3, 14, 0.075, wood))
save('tap', 0.09, note(1500, 0.09, 75, 0, wood), note(420, 0.09, 60))
save('pop', 0.16, pop)
save('chime', 0.8, note(1318.51, 0.8, 6, 0, bell))
save('paper', 0.21, paper())
