import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).parents[1]))
from speech import SR, split_long, trim_loop


def test_long_speech_is_cut_at_quiet_points_without_gaps():
    audio = np.ones(80 * SR, np.float32)
    audio[20 * SR:20 * SR + SR // 10] = 0
    p = split_long(audio, 0, len(audio))
    assert p[0][0] == 0 and p[-1][1] == len(audio)
    assert all(x[1] == y[0] for x, y in zip(p, p[1:])) and all(0 < b - a <= 25 * SR for a, b in p)
    assert 20 * SR <= p[0][1] <= 20 * SR + SR // 10


def test_short_speech_is_untouched():
    assert split_long(np.ones(SR), 0, SR) == [(0, SR)]


def test_stuck_decoder_phrase_kept_once():
    w = lambda t: [(0, 0, x) for x in t.split()]
    assert trim_loop(w("ok go on go on go on")) == w("ok go on") and trim_loop(w("no no")) == w("no no")
