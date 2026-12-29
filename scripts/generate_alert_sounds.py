"""Generate LoopChat's own tiny PCM alert assets (no downloads or dependencies)."""
import math
from pathlib import Path
import struct
import wave

ROOT = Path(__file__).resolve().parents[1]
RATE = 24000

def tone(kind, seconds):
    samples = []
    for i in range(round(seconds * RATE)):
        t = i / RATE
        if kind == 'mention':
            level = min(t / .008, 1) * math.exp(-t * 11)
            value = math.sin(2 * math.pi * 880 * t) + .45 * math.sin(2 * math.pi * 1320 * t)
        else:
            phase = t % 2.4
            u = phase if phase < .32 else phase - .48
            level = min(u / .012, (.32 - u) / .025, 1) if 0 <= u < .32 else 0
            value = math.sin(2 * math.pi * 660 * t) + .4 * math.sin(2 * math.pi * 880 * t)
        samples.append(struct.pack('<h', round(9000 * max(0, level) * value)))
    return b''.join(samples)

def main():
    for kind, seconds in [('mention', .45), ('ring', 2.4)]:
        for folder, name in [
            (ROOT / 'app/assets/audio', f'{kind}.wav'),
            (ROOT / 'app/android/app/src/main/res/raw', f'loopchat_{kind}.wav'),
        ]:
            folder.mkdir(parents=True, exist_ok=True)
            with wave.open(str(folder / name), 'wb') as out:
                out.setparams((1, 2, RATE, 0, 'NONE', 'not compressed'))
                out.writeframes(tone(kind, seconds))

if __name__ == '__main__':
    main()
