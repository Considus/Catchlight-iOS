#!/usr/bin/env python3
"""Checks encode.py's search for the lowest CRF whose file fits under the size ceiling.

    python3 -I test_encode_crf_search.py

No ffmpeg needed: a fake encoder stands in, its size falling as the CRF rises. The search must give
the same answer as a walk from the lowest CRF upwards, and must say when nothing fits.
"""
import importlib.util, os, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("encode", os.path.join(HERE, "encode.py"))
encode = importlib.util.module_from_spec(spec)
spec.loader.exec_module(encode)


def fake(start, step, log=None):
    """An encoder whose file is `start` bytes at CRF 20, `step` fewer per CRF above it."""
    def make(crf):
        if log is not None:
            log.append(crf)
        return max(start - step * (crf - 20), 1_000)
    return make


def walk(make, lo, hi, ceiling):
    """The old linear search, as the reference answer."""
    for crf in range(lo, hi + 1):
        if make(crf) <= ceiling:
            return crf
    return None


class CrfSearch(unittest.TestCase):
    def test_matches_the_linear_walk(self):
        for start in range(150_000, 600_000, 7_919):
            for lo, hi in ((20, 39), (20, 32), (26, 44)):
                make = fake(start, 15_000)
                crf, size = encode.find_fits_crf(make, lo, hi, 200_000)
                self.assertEqual(crf, walk(make, lo, hi, 200_000), (start, lo, hi))
                if crf is not None:
                    self.assertEqual(size, make(crf))

    def test_returns_the_crf_not_the_size(self):
        crf, size = encode.find_fits_crf(fake(300_000, 10_000), 30, 44, 150_000)
        self.assertEqual((crf, size), (35, 150_000))

    def test_says_when_nothing_fits(self):
        crf, size = encode.find_fits_crf(fake(999_999, 0), 20, 39, 200_000)
        self.assertIsNone(crf)
        self.assertEqual(size, 999_999)

    def test_takes_few_encodes(self):
        log = []
        encode.find_fits_crf(fake(360_000, 10_000, log), 20, 39, 200_000)
        self.assertLessEqual(len(log), 6, log)  # the linear walk takes 17 here (CRF 20 to 36)


if __name__ == "__main__":
    unittest.main()
