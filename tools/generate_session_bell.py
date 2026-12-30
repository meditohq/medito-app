"""Generate Medito's original, deterministic singing-bowl bells (no samples).
Run: python3 tools/generate_session_bell.py

Writes the single strike used for the beginning, middle and interval bells,
three slight variations of it, and a three-strike version for the end of the
session, so the closing bell cannot be mistaken for one more interval bell.

The single strike is 6 seconds long. The closing bell must stay exactly 8
seconds long: it is scheduled 8 seconds before the track ends (see
session_bell_schedule.dart).
"""
import math
import random
import struct
import wave
from pathlib import Path

rate = 44100
seconds = 6
fundamental = 256.0

# Modes of a struck metal bowl. The overtones sit at the inharmonic ratios of
# a bowl's flexural modes (roughly 1 : 2.8 : 5.3 : 8.4 : 12), which is what
# makes it read as a bowl rather than a plain tone.
# (ratio, level, decay seconds, beat Hz, attack seconds)
modes = [
    (1.00, 1.000, 3.20, 0.50, .050),
    (2.82, 0.500, 2.40, 0.95, .022),
    (5.31, 0.200, 1.50, 1.70, .012),
    (8.43, 0.065, 0.90, 2.60, .008),
    (12.05, 0.022, 0.50, 3.60, .006),
]
# No bowl is perfectly round, so every mode rings as two close frequencies.
# Their slow beating is the "singing" shimmer; a weaker twin keeps it a gentle
# wobble instead of a full tremolo.
twin_level = .6

# The file has to be silent by its end, but a short fade there sounds like
# the bowl was cut off. So the fade is spread over most of the file: it bends
# the natural ring-out gradually and the bell is already quiet (about -40 dB)
# a second before it reaches zero at 5.75 seconds.
fade_start = 1.5
fade_end = 5.75


def mode_value(t, ratio, level, decay, beat, attack, phase=0.0, twin_phase=0.0):
    hz = fundamental * ratio
    # A soft-mallet strike: low modes bloom a little later than the high ones,
    # so the onset is a rounded "bong" with no click.
    progress = min(1.0, t / attack)
    onset = .5 * (1 - math.cos(math.pi * progress))
    tone = (math.sin(2 * math.pi * (hz - beat / 2) * t + phase)
            + twin_level * math.sin(2 * math.pi * (hz + beat / 2) * t + twin_phase))
    return level * onset * math.exp(-t / decay) * tone


def write_bell(name, seconds, fade_from, fade_to, strikes, peak=.8, seed=None,
               attack_scale=1.0, jitter=0.0):
    """strikes: (time, strength, brightness) per strike, plus what makes a
    repeated strike sound played rather than pasted - see end_strikes.

    A seed makes this a variation: the mallet lands at a different moment of
    the bowl's shimmer, so the wobble of the ring-out is not the same twice.
    attack_scale is how hard the mallet is (below 1 is a harder, quicker
    strike) and jitter how unevenly it excites the modes, which is what moving
    the strike around the rim does."""
    rng = random.Random(256 if seed is None else seed)
    varied = seed is not None
    voices = []
    for index, (at, strength, brightness) in enumerate(strikes):
        first = index == 0 and not varied
        voices.append((
            at,
            # A softer strike excites the high modes less, so it is duller.
            [
                (ratio,
                 level * strength * brightness ** order
                 * (1 + (rng.uniform(-jitter, jitter) if order and jitter else 0.0)),
                 decay, beat, attack * attack_scale,
                 0.0 if first else rng.uniform(0, 2 * math.pi),
                 0.0 if first else rng.uniform(0, 2 * math.pi))
                for order, (ratio, level, decay, beat, attack) in enumerate(modes)
            ],
        ))
    times = [at for at, _ in voices]
    samples = []
    thud = 0.0
    for i in range(rate * seconds):
        t = i / rate
        fade_progress = max(0.0, min(1.0, (t - fade_from) / (fade_to - fade_from)))
        fade = .5 * (1 + math.cos(math.pi * fade_progress))
        value = 0.0
        for index, (at, voice) in enumerate(voices):
            if t < at:
                continue
            ring = sum(mode_value(t - at, *mode) for mode in voice)
            # The mallet touching the bowl again briefly mutes what was
            # already ringing, so each new strike takes over from the last
            # instead of piling on top of it.
            for later in times[index + 1:]:
                if t >= later:
                    ring *= restrike_damping + (1 - restrike_damping) * math.exp(
                        -(t - later) / .004) if t - later < .03 else restrike_damping
            value += ring
        # The padded mallet landing: a few milliseconds of low thump.
        since = min((t - at for at in times if t >= at), default=None)
        noise = rng.uniform(-1, 1) * mallet_level * math.exp(-since / .010) \
            if since is not None and since < .08 else 0.0
        thud += .06 * (noise - thud)
        value += thud
        samples.append(value * fade)
    scale = peak * 32767 / max(abs(s) for s in samples)
    path = Path(__file__).resolve().parents[1] / 'assets/audio' / name
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), 'wb') as output:
        output.setnchannels(1)
        output.setsampwidth(2)
        output.setframerate(rate)
        output.writeframes(b''.join(struct.pack('<h', round(s * scale)) for s in samples))
    print(path)


# The closing bell is struck three times by hand, unhurried: the gaps are not
# quite even, the middle strike is a touch softer and duller, and each strike
# lands on a bowl that is still ringing.
# (time, strength, brightness)
end_strikes = (
    (0.00, 1.00, 1.00),
    (2.12, 0.82, 0.86),
    (4.05, 0.93, 0.94),
)
# How much of the earlier ring survives the mallet touching the bowl again.
restrike_damping = .55
mallet_level = 1.2

# Renamed whenever the sound changes: installed apps cache bells by file name.
write_bell('session_bell_v3.wav', seconds, fade_start, fade_end, ((0.0, 1.0, 1.0),))
write_bell('session_bell_end_v1.wav', 8, 5.2, 7.75, end_strikes)

# Nobody strikes a bowl the same way twice. The players pick a different one
# of these for each bell, so a bell every minute does not sound like a
# recording on repeat. They differ clearly in loudness, brightness and how
# hard the mallet lands, but it is still the same bowl at the same pitch.
# (suffix, strength, brightness, attack scale)
for suffix, strength, brightness, attack_scale in (
    ('b', .72, .78, 1.5),   # soft and mellow
    ('c', .95, 1.25, .7),   # a firmer strike, brighter
    ('d', .62, 1.02, 1.2),  # the quietest
):
    write_bell(f'session_bell_v3_{suffix}.wav', seconds, fade_start, fade_end,
               ((0.0, 1.0, brightness),), peak=.8 * strength, seed=ord(suffix),
               attack_scale=attack_scale, jitter=.3)
