import unittest
import numpy as np
from decoder import events


class DecoderTests(unittest.TestCase):
    def test_shared_attack_and_close_repeat(self):
        scores = np.zeros((50, 5))
        scores[10, 0] = .9
        scores[12, 1] = .8
        scores[19, 1] = .7
        power = np.ones((2, 50, 10))
        notes = events(scores, power, True)
        self.assertEqual([(n['piece'], n['t']) for n in notes],
                         [('kick', .1), ('snare', .1), ('snare', .19)])
        self.assertFalse(events(scores, power * 0, True))

    def test_stereo_ticks_without_model_support(self):
        scores = np.zeros((100, 5))
        power = np.zeros((2, 100, 10))
        power[1, [10, 30, 50, 70], 8] = 1
        self.assertEqual([n['piece'] for n in events(scores, power, True)], ['hihatClosed']*4)
        self.assertFalse(events(scores, power, False))

    def test_snare_tail_does_not_force_pedal(self):
        scores = np.zeros((50, 5))
        scores[10] = [.9, .85, .5, .8, 0]
        power = np.zeros((2, 50, 10))
        power[:, 10:16] = 1
        self.assertEqual([n['piece'] for n in events(scores, power, True)],
                         ['kick', 'snare', 'hihatClosed'])
