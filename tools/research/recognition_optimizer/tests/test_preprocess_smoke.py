import unittest, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import numpy as np
from recognition_optimizer.preprocess.transforms import flatten_illumination, apply_pipeline, TransformStep, PageScale

class PreprocessTest(unittest.TestCase):
    def test_flatten_reduces_background_gradient(self):
        h, w = 120, 160
        yy, xx = np.mgrid[0:h, 0:w]
        img = (80 + 100 * xx / w).astype(np.uint8)
        out, info = flatten_illumination(img, sigma_px=40.0)
        self.assertEqual(out.shape, img.shape)
        self.assertLess(float(np.std(out)), float(np.std(img)))
        self.assertIn("sigma_px", info)
    def test_identity_pipeline_is_deterministic(self):
        img = np.full((40, 50, 3), 200, dtype=np.uint8)
        a = apply_pipeline(img, [TransformStep("identity")], PageScale(dpi=200.0))
        b = apply_pipeline(img, [TransformStep("identity")], PageScale(dpi=200.0))
        self.assertTrue(np.array_equal(a.image, b.image))

if __name__ == "__main__": unittest.main()
