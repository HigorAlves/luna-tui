#!/usr/bin/env python3
"""Renders Luna's sounds: every WAV in apple/Luna/Resources/sounds/ comes from here.

    python3 scripts/notch/make-sounds.py

Each sound is a short recipe — soft plucks, glides and a breath of noise —
mixed to mono, given a little width, and set to the level the app expects of
it (`LEVEL`: quiet ticks for the pointer, louder chimes for what needs you).
Noise is seeded, so a run writes the same bytes every time. Change a recipe,
render, listen in the app; never edit the WAVs by hand.

Only the standard library: 48 kHz, 16-bit stereo, like the app's player wants.
"""
import array
import math
import pathlib
import random
import wave

RATE = 48_000
OUT = pathlib.Path(__file__).resolve().parents[2] / "apple" / "Luna" / "Resources" / "sounds"

# Each sound's loudness (RMS, dBFS) in the mix. The player runs at 0.12, so
# these are loud on disk and gentle in the ear; what matters is the balance.
LEVEL = {
    "hover": -49, "tick": -52, "blip": -41, "wink": -42.5, "pop": -38.5,
    "close": -37, "open": -34.5, "peek": -35, "send": -36, "work": -35.5,
    "sleep": -33.5, "slap": -32, "search": -32, "think": -31, "annoyed": -31,
    "yawn": -29, "approve": -28.5, "rate": -28, "love": -27, "attach": -26,
    "gulp": -26, "question": -25.5, "dizzy": -25, "greet": -24, "proud": -24,
    "approval": -23.5, "error": -23, "finish": -20,
}


# MARK: - Building blocks: each returns a list of mono samples

def seconds(n):
    return int(n * RATE)


def note(name):
    """'C5', 'F#4', 'Bb3' to hertz (A4 = 440)."""
    steps = {"C": -9, "D": -7, "E": -5, "F": -4, "G": -2, "A": 0, "B": 2}
    pitch, octave = name[:-1], int(name[-1])
    offset = steps[pitch[0]] + pitch.count("#") - pitch.count("b")
    return 440 * 2 ** ((offset + 12 * (octave - 4)) / 12)


def glide(start, end, length, shape="sine", curve=1.0, vibrato=(0, 0), attack=0.008, decay=None, harmonics=()):
    """A tone sliding from `start` to `end` Hz. `vibrato` is (rate Hz, depth
    as a fraction of the pitch); `decay` makes it fade like a struck thing
    rather than hold; `harmonics` adds (multiple, level) overtones."""
    n = seconds(length)
    out, phase = [], 0.0
    for i in range(n):
        t = i / RATE
        k = (i / n) ** curve
        f = start * (end / start) ** k if start > 0 and end > 0 else start + (end - start) * k
        if vibrato[0]:
            f *= 1 + vibrato[1] * math.sin(2 * math.pi * vibrato[0] * t)
        phase += 2 * math.pi * f / RATE
        if shape == "triangle":
            v = 2 / math.pi * math.asin(math.sin(phase))
        else:
            v = math.sin(phase)
        for multiple, level in harmonics:
            v += level * math.sin(multiple * phase)
        env = min(1.0, t / attack) if attack else 1.0
        env *= math.exp(-t / decay) if decay else min(1.0, (length - t) / 0.03)
        out.append(v * env)
    return out


def pluck(freq, length=0.4, brightness=0.35, decay=0.12):
    """A soft struck note — kalimba more than piano: a sine with a quick,
    fading octave on top."""
    n = seconds(length)
    out = []
    for i in range(n):
        t = i / RATE
        body = math.sin(2 * math.pi * freq * t) * math.exp(-t / decay)
        shine = brightness * math.sin(2 * math.pi * 2 * freq * t) * math.exp(-t / (decay * 0.35))
        out.append((body + shine) * min(1.0, t / 0.002))
    return out


def bell(freq, length=0.8, decay=0.3):
    """A small bell: inharmonic partials that fade at their own pace."""
    n = seconds(length)
    partials = [(1.0, 1.0, 1.0), (2.76, 0.35, 0.45), (5.4, 0.15, 0.25), (8.93, 0.06, 0.15)]
    out = []
    for i in range(n):
        t = i / RATE
        v = sum(level * math.sin(2 * math.pi * freq * ratio * t) * math.exp(-t / (decay * life))
                for ratio, level, life in partials)
        out.append(v * min(1.0, t / 0.002))
    return out


def noise(length, low=0.0, high=1.0, seed=1, attack=0.01, decay=None, sweep=None):
    """Filtered noise: `low`/`high` set one-pole filters (0…1, higher is
    brighter); `sweep` (from, to) moves the low-pass across the sound."""
    rng = random.Random(seed)
    n = seconds(length)
    out, lp, hp_in, hp_out = [], 0.0, 0.0, 0.0
    for i in range(n):
        t = i / RATE
        x = rng.uniform(-1, 1)
        cut = sweep[0] + (sweep[1] - sweep[0]) * i / n if sweep else high
        lp += cut * (x - lp)
        hp_out = (1 - low) * (hp_out + lp - hp_in)
        hp_in = lp
        env = min(1.0, t / attack) if attack else 1.0
        env *= math.exp(-t / decay) if decay else min(1.0, (length - t) / 0.05)
        out.append(hp_out * env)
    return out


def at(time, sound, gain=1.0):
    """`sound` placed `time` seconds into the mix."""
    return (seconds(time), sound, gain)


def mix(*parts, length=None):
    end = max(start + len(s) for start, s, _ in parts)
    total = max(end, seconds(length)) if length else end
    out = [0.0] * total
    for start, sound, gain in parts:
        for i, v in enumerate(sound):
            out[start + i] += v * gain
    return out


# MARK: - The sounds

def hover():
    return mix(at(0, glide(1500, 1700, 0.06, decay=0.015)), length=0.08)

def tick():
    return mix(at(0, noise(0.02, low=0.6, high=0.7, seed=3, attack=0.0005, decay=0.004)),
               at(0, glide(2400, 2200, 0.05, decay=0.008), 0.6), length=0.07)

def blip():
    return mix(at(0, pluck(note("E6"), 0.1, brightness=0.2, decay=0.025)))

def wink():
    return mix(at(0, glide(note("A5"), note("E6"), 0.08, decay=0.05)),
               at(0.09, pluck(note("A6"), 0.12, decay=0.03), 0.6))

def pop():
    return mix(at(0, glide(320, 950, 0.07, curve=0.6, decay=0.04)),
               at(0.05, noise(0.06, low=0.5, high=0.5, seed=5, attack=0.001, decay=0.012), 0.25), length=0.38)

def open_():
    return mix(at(0, noise(0.45, low=0.3, seed=7, attack=0.12, sweep=(0.02, 0.25)), 0.5),
               at(0.08, pluck(note("G5"), 0.25, decay=0.08), 0.8),
               at(0.18, pluck(note("D6"), 0.3, decay=0.1)), length=0.5)

def close():
    return mix(at(0, noise(0.38, low=0.3, seed=8, attack=0.02, sweep=(0.25, 0.02)), 0.5),
               at(0.02, pluck(note("D6"), 0.2, decay=0.07), 0.8),
               at(0.12, pluck(note("G5"), 0.3, decay=0.09)), length=0.43)

def peek():
    return mix(at(0, glide(520, 780, 0.12, curve=0.7, decay=0.09)),
               at(0.14, pluck(note("B5"), 0.3, decay=0.08), 0.7), length=0.45)

def greet():
    return mix(at(0, glide(note("C5"), note("E5"), 0.14, decay=0.12), 0.7),
               at(0.16, pluck(note("G5"), 0.4, decay=0.12)),
               at(0.28, pluck(note("C6"), 0.45, decay=0.15), 0.9), length=0.75)

def work():
    return mix(at(0, pluck(note("D5"), 0.2, decay=0.06)),
               at(0.09, pluck(note("A5"), 0.29, decay=0.08), 0.85), length=0.38)

def think():
    return mix(at(0, glide(390, 455, 0.44, shape="triangle", curve=0.5, vibrato=(5, 0.01),
                           attack=0.06, harmonics=((2, 0.15),))), length=0.44)

def search():
    return mix(*[at(0.11 * i, pluck(freq, 0.14, brightness=0.15, decay=0.03), 0.8 + 0.1 * i)
                 for i, freq in enumerate([note("E6"), note("G6"), note("B6")])], length=0.46)

def sleep():
    return mix(at(0, glide(330, 250, 0.45, shape="triangle", vibrato=(3, 0.01), attack=0.15)), length=0.45)

def yawn():
    return mix(at(0, glide(520, 210, 0.7, curve=0.6, vibrato=(4.5, 0.02), attack=0.12, harmonics=((2, 0.2),))),
               at(0.05, noise(0.6, low=0.2, high=0.12, seed=9, attack=0.2), 0.3), length=0.73)

def love():
    return mix(at(0, glide(note("E5"), note("G#5"), 0.35, vibrato=(6, 0.008), decay=0.4)),
               at(0.3, glide(note("G#5"), note("B5"), 0.45, vibrato=(6, 0.01), decay=0.35), 0.9), length=0.79)

def proud():
    return mix(*[at(0.09 * i, pluck(note(n), 0.55 - 0.05 * i, brightness=0.45, decay=0.14), 0.8 + 0.05 * i)
                 for i, n in enumerate(["G4", "C5", "E5", "G5"])], length=0.86)

def slap():
    return mix(at(0, noise(0.08, low=0.15, high=0.6, seed=11, attack=0.0005, decay=0.02)),
               at(0, glide(160, 55, 0.25, decay=0.07), 1.1), length=0.6)

def annoyed():
    return mix(at(0, glide(300, 270, 0.16, shape="triangle", vibrato=(14, 0.02), decay=0.15)),
               at(0.2, glide(270, 200, 0.32, shape="triangle", vibrato=(14, 0.025), decay=0.18)), length=0.59)

def dizzy():
    return mix(at(0, glide(760, 300, 0.95, vibrato=(7, 0.08), attack=0.02, decay=0.6, harmonics=((3, 0.1),))), length=0.98)

def approval():
    return mix(at(0, bell(note("E5"), 0.5, decay=0.25)),
               at(0.22, bell(note("B5"), 0.66, decay=0.3)), length=0.88)

def question():
    return mix(at(0, glide(500, 760, 0.3, curve=1.6, decay=0.35, harmonics=((2, 0.12),))),
               at(0.32, pluck(note("A5"), 0.38, decay=0.1), 0.8), length=0.7)

def error():
    return mix(at(0, bell(note("E4"), 0.45, decay=0.2)),
               at(0.2, bell(note("C4"), 0.64, decay=0.3), 1.1),
               at(0.2, bell(note("C#4"), 0.64, decay=0.2), 0.25), length=0.84)

def rate():
    return mix(*[at(0.17 * i, glide(note(n), note(n) * 0.98, 0.33, shape="triangle", decay=0.18), 1 - 0.12 * i)
                 for i, n in enumerate(["A4", "F4", "D4"])], length=0.67)

def finish():
    return mix(*[at(0.08 * i, bell(note(n), 1.16 - 0.08 * i, decay=0.35), 0.75 + 0.08 * i)
                 for i, n in enumerate(["C5", "E5", "G5", "C6"])], length=1.16)

def approve():
    return mix(at(0, pluck(note("G5"), 0.25, decay=0.08)),
               at(0.1, pluck(note("D6"), 0.5, brightness=0.45, decay=0.14), 1.1), length=0.6)

def gulp():
    return mix(at(0, glide(720, 170, 0.22, curve=0.5, decay=0.12)),
               at(0.26, glide(260, 600, 0.06, decay=0.03), 0.5),
               at(0.36, pluck(note("C5"), 0.35, decay=0.1), 0.4), length=0.75)

def send():
    return mix(at(0, noise(0.42, low=0.4, seed=13, attack=0.03, sweep=(0.05, 0.4)), 0.45),
               at(0.05, glide(600, 1200, 0.25, curve=0.7, decay=0.12), 0.8), length=0.48)

def attach():
    return mix(at(0, noise(0.015, low=0.6, high=0.8, seed=17, attack=0.0005, decay=0.004), 0.8),
               *[at(0.07 + 0.06 * i, pluck(note(n), 0.75 - 0.06 * i, decay=0.16), 0.85)
                 for i, n in enumerate(["C5", "G5", "C6"])], length=0.9)


SOUNDS = {
    "hover": hover, "tick": tick, "blip": blip, "wink": wink, "pop": pop, "open": open_, "close": close,
    "peek": peek, "greet": greet, "work": work, "think": think, "search": search, "sleep": sleep,
    "yawn": yawn, "love": love, "proud": proud, "slap": slap, "annoyed": annoyed, "dizzy": dizzy,
    "approval": approval, "question": question, "error": error, "rate": rate, "finish": finish,
    "approve": approve, "gulp": gulp, "send": send, "attach": attach,
}


# MARK: - Writing

def stereo(mono):
    """A little width: the right channel a third of a millisecond late, and a
    soft early reflection on each side."""
    lag, room = seconds(0.0003), (seconds(0.019), seconds(0.027))
    def tap(i, d):
        return mono[i - d] if i >= d else 0.0
    left = [v + 0.12 * tap(i, room[0]) for i, v in enumerate(mono)]
    right = [tap(i, lag) + 0.12 * tap(i, room[1]) for i in range(len(mono))]
    return left, right


def leveled(samples, rms_db):
    rms = math.sqrt(sum(v * v for v in samples) / len(samples)) or 1.0
    gain = 10 ** (rms_db / 20) / rms
    peak = max(abs(v) for v in samples) * gain
    # Never past 0.95: a level that would clip is turned down instead.
    if peak > 0.95:
        gain *= 0.95 / peak
    return [v * gain for v in samples]


def write(name, samples):
    left, right = stereo(leveled(samples, LEVEL[name]))
    frames = array.array("h", (int(round(max(-1.0, min(1.0, v)) * 32767)) for pair in zip(left, right) for v in pair))
    with wave.open(str(OUT / f"{name}.wav"), "wb") as out:
        out.setnchannels(2)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(frames.tobytes())


if __name__ == "__main__":
    assert set(SOUNDS) == set(LEVEL), "every sound needs a level, and every level a sound"
    for name, recipe in SOUNDS.items():
        write(name, recipe())
        print(f"wrote {name}.wav")
