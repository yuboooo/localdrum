import unittest
import numpy as np
from evidence import LABELS, fuse, isolated_treble, spectrum


class EvidenceTest(unittest.TestCase):
    def test_alignment(self):
        a = np.zeros((12, 5))
        a[4, 2] = .8
        b = np.roll(a, 2, axis=0)
        self.assertAlmostEqual(fuse(a, b, LABELS)[4, 2], .8)
        self.assertLess(fuse(a, 0*b, LABELS)[4, 2], .8)
        with self.assertRaises(ValueError):
            fuse(a, b[:5], LABELS)

    def test_stereo_and_silence(self):
        a = np.sin(np.arange(44100) * 1.3)
        x = spectrum(np.stack([a, -a]))
        self.assertGreater(x.mean(0).max(), 1)
        self.assertFalse(isolated_treble(0*x.mean(0), []))

    def test_short_attacks_and_no_copies(self):
        p = np.zeros((120, 10))
        p[[10, 30, 70, 90], 8] = 1
        self.assertEqual([h["t"] for h in isolated_treble(p, [dict(piece="ride", t=.3)])], [.1, .7, .9])


if __name__ == "__main__":
    unittest.main()
