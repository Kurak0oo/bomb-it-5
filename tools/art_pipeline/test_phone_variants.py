import unittest

from tools.art_pipeline.phone_variants import SEQUENCES, select


class PhoneVariantsTest(unittest.TestCase):
    def setUp(self):
        self.tracks = {}
        for i, (path, count) in enumerate(SEQUENCES.items()):
            self.tracks[path] = {
                str(t): dict(file=f"{i}-{t % count}.png", pixel_origin=[0, -2],
                             pixel_size=[3, 6], scale=3)
                for t in range(count + 1)
            }
        self.manifest = dict(sequences=self.tracks, pieces={})
        self.track = next(iter(self.tracks.values()))

    def test_repeats_and_other_tracks(self):
        self.tracks["stars"] = {"0": {"file": "star.png"}}
        frames = select(self.manifest)
        self.assertEqual(len(frames), 242)
        self.assertEqual(sum(f["background"] for f in frames.values()), 130)
        self.assertNotIn("star.png", frames)
        self.assertEqual(len(self.track), 66)

    def test_reused_image_with_different_origin(self):
        self.track["0"]["pixel_origin"] = [1, -2]
        with self.assertRaisesRegex(ValueError, "registration"):
            select(self.manifest)

    def test_unrelated_use(self):
        self.manifest["pieces"]["other"] = self.track["0"]
        with self.assertRaisesRegex(ValueError, "outside"):
            select(self.manifest)

    def test_missing_frame(self):
        del self.track["1"]
        with self.assertRaisesRegex(ValueError, "expected"):
            select(self.manifest)
