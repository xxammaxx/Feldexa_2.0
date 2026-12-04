"""Contract, negative and text-mask preservation tests for preprocess transforms."""

import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import cv2
import numpy as np

from recognition_optimizer.preprocess import dataset
from recognition_optimizer.preprocess.compare import (
    VARIANTS,
    _summarise,
    harmonic_mean,
    variant_steps,
)
from recognition_optimizer.preprocess.evaluate import PixelBox, text_mask_metrics
from recognition_optimizer.preprocess.masks import build_field_mask, build_text_mask
from recognition_optimizer.preprocess.transforms import (
    PageScale,
    TransformStep,
    apply_step,
    apply_step_with_info,
    apply_pipeline,
    binarize,
    contrast_stretch,
    correct_perspective,
    correct_shadow,
    denoise,
    deskew,
    flatten_illumination,
    parse_step,
)

TRANSFORM_NAMES = (
    "identity",
    "flatten",
    "shadow",
    "deskew",
    "perspective",
    "clahe",
    "contrast",
    "denoise",
    "binarize",
)


def synthetic_form() -> tuple[np.ndarray, tuple[PixelBox, ...]]:
    """A small synthetic form: coloured header, printed text, frame, checkbox."""
    height, width = 210, 300
    image = np.full((height, width, 3), 245, dtype=np.uint8)
    image[:35] = (215, 230, 245)
    image[45:50, 20:200] = 30
    image[60:65, 20:250] = 30
    image[80:86, 20:150] = 30
    cv2.rectangle(image, (20, 110), (160, 150), (20, 20, 20), 2)
    cv2.rectangle(image, (200, 110), (216, 126), (20, 20, 20), 2)
    boxes = (
        PixelBox(18, 43, 205, 52),
        PixelBox(18, 58, 255, 67),
        PixelBox(18, 78, 155, 88),
    )
    return image, boxes


def masks(image: np.ndarray):
    rgb = image if image.ndim == 3 else np.repeat(image[:, :, None], 3, axis=2)
    height, width = rgb.shape[:2]
    field = build_field_mask(rgb, width * 72.0 / 150.0, height * 72.0 / 150.0)
    text = build_text_mask(rgb, field.mask, field.stats)
    return field, text


class TransformContractTest(unittest.TestCase):
    def setUp(self) -> None:
        self.scale = PageScale(150.0)
        self.rgb, self.boxes = synthetic_form()
        _, self.reference_text = masks(self.rgb)

    def test_every_transform_keeps_shape_and_dtype(self) -> None:
        gray = cv2.cvtColor(self.rgb, cv2.COLOR_RGB2GRAY)
        for name in TRANSFORM_NAMES:
            with self.subTest(transform=name):
                color = apply_step(self.rgb, TransformStep(name), self.scale)
                self.assertEqual(color.shape, self.rgb.shape)
                self.assertEqual(color.dtype, np.uint8)
                single = apply_step(gray, TransformStep(name), self.scale)
                self.assertEqual(single.shape, gray.shape)
                self.assertEqual(single.dtype, np.uint8)

    def test_every_transform_is_deterministic(self) -> None:
        for name in TRANSFORM_NAMES:
            with self.subTest(transform=name):
                first = apply_step_with_info(self.rgb, TransformStep(name), self.scale)
                second = apply_step_with_info(self.rgb, TransformStep(name), self.scale)
                self.assertTrue(np.array_equal(first.image, second.image))
                self.assertEqual(first.info, second.info)

    def test_every_transform_rejects_invalid_parameters(self) -> None:
        invalid = {
            "identity": [{"unknown": 1}],
            "flatten": [{"mode": "bad"}, {"unit": "px"}],
            "shadow": [{"kernel_pt": 0.01}, {"max_gain": 0.5}],
            "deskew": [{"max_angle_deg": 0}, {"max_angle_deg": 45}],
            "perspective": [{"corners": [[0, 0], [1, 0], [1, 1]]}],
            "clahe": [{"clip_limit": 0}, {"tile_pt": 0.01}],
            "contrast": [{"low_percentile": 99, "high_percentile": 1}],
            "denoise": [{"method": "none"}],
            "binarize": [{"method": "none"}],
        }
        for name, cases in invalid.items():
            for params in cases:
                with self.subTest(transform=name, params=params):
                    with self.assertRaises(ValueError):
                        apply_step_with_info(
                            self.rgb, TransformStep(name, params), self.scale
                        )

    def test_raw_transform_functions_reject_invalid_arguments(self) -> None:
        gray = cv2.cvtColor(self.rgb, cv2.COLOR_RGB2GRAY)
        with self.assertRaises(ValueError):
            flatten_illumination(gray, sigma_px=0)
        with self.assertRaises(ValueError):
            correct_shadow(gray, kernel_px=2, smooth_px=10)
        with self.assertRaises(ValueError):
            correct_shadow(gray, kernel_px=10, smooth_px=0)
        with self.assertRaises(ValueError):
            correct_shadow(gray, kernel_px=10, smooth_px=5, max_gain=0.9)
        with self.assertRaises(ValueError):
            deskew(gray, max_angle_deg=0, min_angle_deg=0.1, min_line_px=10)
        with self.assertRaises(ValueError):
            correct_perspective(gray, min_area_fraction=0.5, corners=[[0, 0]])
        with self.assertRaises(ValueError):
            contrast_stretch(gray, low_percentile=90, high_percentile=10)
        with self.assertRaises(ValueError):
            denoise(
                gray,
                method="none",
                size_px=3,
                sigma_color=10,
                sigma_space_px=2,
                strength=5,
            )
        with self.assertRaises(ValueError):
            binarize(
                gray,
                method="none",
                block_px=15,
                constant=10,
                sauvola_k=0.2,
            )

    def test_invalid_transform_and_scale_fail(self) -> None:
        with self.assertRaises(ValueError):
            TransformStep("smooth")
        with self.assertRaises(ValueError):
            PageScale(0)
        with self.assertRaises(ValueError):
            PageScale(float("nan"))
        with self.assertRaises(ValueError):
            parse_step("flatten:sigma_pt")
        with self.assertRaises(ValueError):
            parse_step("")

    def test_parse_step_builds_resolved_step(self) -> None:
        step = parse_step("flatten:sigma_pt=90,mode=subtract")
        self.assertEqual(step.name, "flatten")
        self.assertEqual(step.resolved()["sigma_pt"], 90)
        self.assertEqual(step.resolved()["mode"], "subtract")

    def test_pipeline_preserves_shape_and_order(self) -> None:
        pipeline = apply_pipeline(
            self.rgb,
            [TransformStep("flatten"), TransformStep("clahe")],
            self.scale,
        )
        self.assertEqual(pipeline.names, ("flatten", "clahe"))
        self.assertEqual(pipeline.image.shape, self.rgb.shape)
        self.assertEqual(pipeline.image.dtype, np.uint8)

    def test_binarize_keeps_rgb_channels_equal(self) -> None:
        binary = apply_step(self.rgb, TransformStep("binarize"), self.scale)
        self.assertTrue(np.array_equal(binary[:, :, 0], binary[:, :, 1]))
        self.assertTrue(np.array_equal(binary[:, :, 1], binary[:, :, 2]))


class TextMaskPreservationTest(unittest.TestCase):
    def test_no_transform_inverts_the_text_mask(self) -> None:
        scale = PageScale(150.0)
        rgb, boxes = synthetic_form()
        _, reference = masks(rgb)
        for name in TRANSFORM_NAMES:
            with self.subTest(transform=name):
                candidate = apply_step(rgb, TransformStep(name), scale)
                _, transformed = masks(candidate)
                metrics = text_mask_metrics(reference, transformed, boxes, ())
                self.assertFalse(metrics["false_inversion"])
                self.assertGreater(metrics["candidate_polarity"], 0)
                self.assertGreaterEqual(metrics["text_dark_recall"], 0.95)
                self.assertLessEqual(metrics["text_dark_lost_fraction"], 0.05)


class EdgeCaseTest(unittest.TestCase):
    def setUp(self) -> None:
        self.scale = PageScale(150.0)
        self.cases = {
            "blank_white": np.full((120, 160, 3), 255, dtype=np.uint8),
            "blank_gray": np.full((120, 160, 3), 200, dtype=np.uint8),
            "dark": np.full((120, 160, 3), 25, dtype=np.uint8),
            "colored": np.tile(
                np.array([250, 235, 200], dtype=np.uint8), (120, 160, 1)
            ),
        }

    def test_edge_inputs_stay_finite_and_uint8(self) -> None:
        for case_name, image in self.cases.items():
            for name in TRANSFORM_NAMES:
                with self.subTest(case=case_name, transform=name):
                    out = apply_step(image, TransformStep(name), self.scale)
                    self.assertEqual(out.shape, image.shape)
                    self.assertEqual(out.dtype, np.uint8)
                    again = apply_step(image, TransformStep(name), self.scale)
                    self.assertTrue(np.array_equal(out, again))

    def test_blank_white_stays_blank(self) -> None:
        image = self.cases["blank_white"]
        for name in TRANSFORM_NAMES:
            with self.subTest(transform=name):
                out = apply_step(image, TransformStep(name), self.scale)
                self.assertEqual(int(out.min()), 255)
                self.assertEqual(int(out.max()), 255)

    def test_flatten_and_shadow_do_not_darken_clean_page_borders(self) -> None:
        for case_name in ("blank_white", "colored"):
            image = self.cases[case_name]
            original_border = self._border_mean(image)
            for name in ("flatten", "shadow"):
                with self.subTest(case=case_name, transform=name):
                    out = apply_step(image, TransformStep(name), self.scale)
                    self.assertGreaterEqual(
                        self._border_mean(out), original_border - 1.0
                    )

    def test_shadow_only_brightens_a_dark_page(self) -> None:
        image = self.cases["dark"]
        out = apply_step(image, TransformStep("shadow"), self.scale)
        self.assertGreaterEqual(float(out.mean()), float(image.mean()) - 0.5)

    def test_colour_is_not_collapsed_except_by_binarize(self) -> None:
        image = self.cases["colored"]
        for name in TRANSFORM_NAMES:
            if name == "binarize":
                continue
            with self.subTest(transform=name):
                out = apply_step(image, TransformStep(name), self.scale).astype(
                    np.int16
                )
                spread = int(np.max(out) - np.min(out))
                self.assertGreaterEqual(spread, 30)

    @staticmethod
    def _border_mean(image: np.ndarray) -> float:
        border = np.concatenate(
            [image[0], image[-1], image[:, 0], image[:, -1]]
        ).astype(np.float32)
        return float(border.mean())


class DatasetTextLayerTest(unittest.TestCase):
    def test_text_layer_tolerates_control_characters(self) -> None:
        xml = (
            '<html xmlns="http://www.w3.org/1999/xhtml"><body><doc>'
            '<page width="100" height="100"><flow><block xMin="0" yMin="0" '
            'xMax="50" yMax="20"><line xMin="1" yMin="2" xMax="30" yMax="10">'
            "<word xMin=\"1\" yMin=\"2\" xMax=\"30\" yMax=\"10\">A\x07B</word>"
            "</line></block></flow></page></doc></body></html>"
        )
        completed = SimpleNamespace(returncode=0, stdout=xml, stderr="")
        with mock.patch.object(dataset.subprocess, "run", return_value=completed):
            boxes = dataset.text_boxes_pt("unused.pdf", 0)
        self.assertEqual(len(boxes), 1)
        self.assertEqual((boxes[0].x0, boxes[0].y0), (1.0, 2.0))
        self.assertEqual((boxes[0].x1, boxes[0].y1), (30.0, 10.0))


class ComparisonHelpersTest(unittest.TestCase):
    def test_required_variants_exist(self) -> None:
        for name in ("identity", "flatten", "shadow", "deskew", "clahe"):
            self.assertIn(name, VARIANTS)
        combos = [name for name in VARIANTS if "+" in name]
        self.assertGreaterEqual(len(combos), 3)

    def test_every_variant_builds_valid_steps(self) -> None:
        rgb, _ = synthetic_form()
        for name in VARIANTS:
            with self.subTest(variant=name):
                steps = variant_steps(name)
                pipeline = apply_pipeline(rgb, steps, PageScale(150.0))
                self.assertEqual(pipeline.image.shape, rgb.shape)
                self.assertEqual(pipeline.image.dtype, np.uint8)

    def test_unknown_variant_fails(self) -> None:
        with self.assertRaises(ValueError):
            variant_steps("no-such-variant")

    def test_harmonic_mean(self) -> None:
        self.assertEqual(harmonic_mean(1.0, 1.0), 1.0)
        self.assertEqual(harmonic_mean(0.0, 0.0), 0.0)
        self.assertAlmostEqual(harmonic_mean(0.5, 1.0), 2.0 / 3.0)
        self.assertIsNone(harmonic_mean(None, 1.0))

    def test_summary_recommends_only_non_destructive_gain(self) -> None:
        def metrics(**overrides):
            row = {
                "lineF1": 0.80,
                "boxIoU": 1.0,
                "ssim": 1.0,
                "lowFrequencyRange": 50.0,
                "textInkRetention": 1.0,
                "textLostBoxFraction": 0.0,
                "textMaskSSIM": 1.0,
                "falseInversion": False,
                "runtimeMsMedian": 1.0,
                "peakRssMb": 100.0,
            }
            row.update(overrides)
            return row

        results = [
            {
                "case": "c",
                "pageIndex": 0,
                "dpi": 150.0,
                "rows": [
                    {"variant": "identity", "metrics": metrics()},
                    {"variant": "flatten", "metrics": metrics(lineF1=0.90)},
                    {"variant": "harmful", "metrics": metrics(lineF1=0.95, falseInversion=True)},
                    {"variant": "lossy", "metrics": metrics(lineF1=0.95, textLostBoxFraction=0.1)},
                ],
            }
        ]
        summary = _summarise(results, ["identity", "flatten", "harmful", "lossy"])
        self.assertEqual(summary["recommended"], ["flatten"])
        self.assertEqual(summary, _summarise(results, ["identity", "flatten", "harmful", "lossy"]))


if __name__ == "__main__":
    unittest.main()
