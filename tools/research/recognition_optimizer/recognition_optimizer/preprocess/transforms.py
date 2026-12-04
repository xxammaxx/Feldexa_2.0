"""Deterministic, parameterised scan/photo transforms for the recognition lab.

Contract
--------
An image is either a grayscale ``uint8`` array of shape ``(height, width)`` or
an RGB ``uint8`` array of shape ``(height, width, 3)`` (channels in R, G, B
order). A 4-channel RGBA input is composited onto white first. Every transform

* keeps the input shape (colour input stays colour; grayscale stays gray),
* returns ``uint8``,
* depends only on its arguments: no clock, randomness, file or network I/O,
* is parameterised in PDF points, resolved to pixels through :class:`PageScale`.

Colour handling is deliberately narrow: a transform changes luminance and the
same per-pixel gain is applied to the three channels. Chroma is preserved by
ratio, not filtered independently; binarisation returns the same binary value in
all three channels. This mirrors the production path, which feeds the mask from
RGBA and the text mask from Rec. 601 luminance.

These transforms are an offline lab. They do not call the product pipeline and
do not claim Android/OCR results.
"""
from __future__ import annotations

import math
from dataclasses import dataclass, field
from typing import Any, Callable, Iterable, Mapping, Sequence

import cv2
import numpy as np

__all__ = [
    "PageScale",
    "TransformStep",
    "StepResult",
    "PipelineResult",
    "TRANSFORMS",
    "apply_step",
    "apply_pipeline",
    "parse_step",
    "luminance601",
    "estimate_skew_angle",
    "detect_page_quad",
]


@dataclass(frozen=True)
class PageScale:
    """Maps PDF points to raster pixels for one render resolution."""

    dpi: float

    def __post_init__(self) -> None:
        if not math.isfinite(self.dpi) or self.dpi <= 0:
            raise ValueError("dpi must be finite and positive")

    def px(self, points: float) -> int:
        return max(1, int(round(points * self.dpi / 72.0)))

    def px_float(self, points: float) -> float:
        return points * self.dpi / 72.0


@dataclass(frozen=True)
class TransformStep:
    """One named transform and its point-valued parameters."""

    name: str
    params: Mapping[str, Any] = field(default_factory=dict)

    def __post_init__(self) -> None:
        if self.name not in TRANSFORMS:
            known = ", ".join(sorted(TRANSFORMS))
            raise ValueError(f"unknown transform {self.name!r}; known: {known}")
        spec = TRANSFORMS[self.name]
        unknown = set(self.params) - set(spec.defaults)
        if unknown:
            raise ValueError(
                f"unknown parameter(s) for {self.name!r}: {', '.join(sorted(unknown))}"
            )

    def resolved(self) -> dict[str, Any]:
        values = dict(TRANSFORMS[self.name].defaults)
        values.update(self.params)
        return values


@dataclass(frozen=True)
class StepResult:
    name: str
    params: dict[str, Any]
    info: dict[str, Any]


@dataclass(frozen=True)
class PipelineResult:
    image: np.ndarray
    steps: tuple[StepResult, ...]

    @property
    def names(self) -> tuple[str, ...]:
        return tuple(step.name for step in self.steps)


@dataclass(frozen=True)
class _TransformSpec:
    function: Callable[..., tuple[np.ndarray, dict[str, Any]]]
    defaults: Mapping[str, Any]
    binary: bool = False
    summary: str = ""


def luminance601(image: np.ndarray) -> np.ndarray:
    """Rec. 601 integer luminance, identical to the production formula."""
    rgb = _as_rgb(image)
    red, green, blue = (rgb[:, :, index].astype(np.int32) for index in range(3))
    value = (299 * red + 587 * green + 114 * blue + 500) // 1000
    return np.clip(value, 0, 255).astype(np.uint8)


def _as_rgb(image: np.ndarray) -> np.ndarray:
    if image.ndim == 2:
        return np.repeat(image[:, :, None], 3, axis=2)
    if image.ndim != 3 or image.shape[2] not in (3, 4):
        raise ValueError("image must be (H, W), (H, W, 3) or (H, W, 4) uint8")
    if image.dtype != np.uint8:
        raise ValueError("image must be uint8")
    if image.shape[2] == 3:
        return image
    alpha = image[:, :, 3:4].astype(np.float32) / 255.0
    rgb = image[:, :, :3].astype(np.float32) * alpha + 255.0 * (1.0 - alpha)
    return np.clip(np.rint(rgb), 0, 255).astype(np.uint8)


def _prepare(image: np.ndarray) -> tuple[np.ndarray | None, np.ndarray]:
    if image.dtype != np.uint8:
        raise ValueError("image must be uint8")
    if image.ndim == 2:
        return None, image.astype(np.float32)
    if image.ndim == 3 and image.shape[2] in (3, 4):
        rgb = _as_rgb(image)
        return rgb, luminance601(rgb).astype(np.float32)
    raise ValueError("image must be (H, W), (H, W, 3) or (H, W, 4) uint8")


def _finish(
    rgb: np.ndarray | None,
    old_luminance: np.ndarray,
    new_luminance: np.ndarray,
    *,
    binary: bool,
) -> np.ndarray:
    new = np.clip(new_luminance, 0.0, 255.0)
    if rgb is None:
        return np.clip(np.rint(new), 0, 255).astype(np.uint8)
    if binary:
        value = np.clip(np.rint(new), 0, 255).astype(np.uint8)
        return np.repeat(value[:, :, None], 3, axis=2)
    gain = (new + 1.0) / (old_luminance + 1.0)
    out = rgb.astype(np.float32) * gain[:, :, None]
    return np.clip(np.rint(out), 0, 255).astype(np.uint8)


def _odd_at_least(value: int, minimum: int = 3) -> int:
    value = max(minimum, int(value))
    return value if value % 2 == 1 else value + 1


def _downscaled_background(gray: np.ndarray, sigma_px: float) -> np.ndarray:
    """Large-sigma Gaussian background with a deterministic decimation."""
    height, width = gray.shape
    factor = max(1, int(math.ceil(sigma_px / 8.0)))
    if factor == 1:
        return cv2.GaussianBlur(
            gray, (0, 0), sigma_px, borderType=cv2.BORDER_REPLICATE
        )
    small = cv2.resize(
        gray,
        (max(1, width // factor), max(1, height // factor)),
        interpolation=cv2.INTER_AREA,
    )
    small = cv2.GaussianBlur(
        small, (0, 0), max(0.5, sigma_px / factor), borderType=cv2.BORDER_REPLICATE
    )
    return cv2.resize(small, (width, height), interpolation=cv2.INTER_CUBIC)


def flatten_illumination(
    gray: np.ndarray,
    *,
    sigma_px: float,
    mode: str = "divide",
    target: float | None = None,
) -> tuple[np.ndarray, dict[str, Any]]:
    """Remove gradual illumination and vignetting.

    ``mode='divide'`` estimates the paper surface with a Gaussian low-pass and
    divides the page by it, mapping the estimated paper highlight to ``target``.
    ``mode='subtract'`` subtracts the surface instead. Only a smooth surface is
    modelled, so local shadows and print remain.
    """
    if sigma_px <= 0:
        raise ValueError("sigma_px must be positive")
    if mode not in ("divide", "subtract"):
        raise ValueError("mode must be 'divide' or 'subtract'")
    background = _downscaled_background(gray, sigma_px)
    anchor = float(np.percentile(background, 95.0)) if target is None else float(target)
    anchor = max(anchor, 1.0)
    if mode == "divide":
        out = gray * (anchor / np.maximum(background, 1.0))
    else:
        out = gray - background + anchor
    return out, {
        "sigma_px": round(float(sigma_px), 3),
        "mode": mode,
        "anchor": round(anchor, 3),
        "background_p05": round(float(np.percentile(background, 5)), 3),
        "background_p95": round(float(np.percentile(background, 95)), 3),
    }


def correct_shadow(
    gray: np.ndarray,
    *,
    kernel_px: int,
    smooth_px: float,
    max_gain: float = 2.5,
) -> tuple[np.ndarray, dict[str, Any]]:
    """Remove local shadow and vignetting with a clipped multiplicative gain.

    The local paper surface is a grayscale morphological closing (it removes
    dark print thinner than the kernel but keeps paper and shadow). The gain is
    clipped to ``[1, max_gain]``: a correction only brightens, so printed dark
    ink is not darkened further and a genuinely dark form face is not flattened.
    """
    if kernel_px < 3:
        raise ValueError("kernel_px must be at least 3")
    if smooth_px <= 0:
        raise ValueError("smooth_px must be positive")
    if max_gain < 1.0:
        raise ValueError("max_gain must be at least 1")
    height, width = gray.shape
    factor = max(1, int(math.ceil(kernel_px / 15.0)))
    small = cv2.resize(
        gray,
        (max(1, width // factor), max(1, height // factor)),
        interpolation=cv2.INTER_AREA,
    )
    k = _odd_at_least(int(round(kernel_px / factor)))
    kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (k, k))
    surface = cv2.morphologyEx(small, cv2.MORPH_CLOSE, kernel)
    surface = cv2.GaussianBlur(
        surface, (0, 0), max(0.5, smooth_px / factor), borderType=cv2.BORDER_REPLICATE
    )
    surface = cv2.resize(surface, (width, height), interpolation=cv2.INTER_CUBIC)
    anchor = max(float(np.percentile(surface, 95.0)), 1.0)
    gain = np.clip(anchor / np.maximum(surface, 1.0), 1.0, float(max_gain))
    return gray * gain, {
        "kernel_px": int(kernel_px),
        "smooth_px": round(float(smooth_px), 3),
        "max_gain": float(max_gain),
        "anchor": round(anchor, 3),
        "mean_gain": round(float(gain.mean()), 4),
        "max_applied_gain": round(float(gain.max()), 4),
    }


def estimate_skew_angle(
    gray: np.ndarray,
    *,
    max_angle_deg: float,
    min_angle_deg: float,
    min_line_px: int,
) -> tuple[float, dict[str, Any]]:
    """Estimate page skew with a projection-profile search.

    The page ink is rotated over a coarse then a fine grid of candidate
    correction angles; the angle that maximises the variance of the horizontal
    projection is the one that lines the text rows up. The search is
    deterministic and costs only a few dozen small rotations. ``min_line_px``
    is used as a minimum ink requirement so a blank or near-blank page returns
    zero instead of an arbitrary angle.
    """
    if max_angle_deg <= 0 or max_angle_deg >= 45:
        raise ValueError("max_angle_deg must be in (0, 45)")
    height, width = gray.shape
    factor = max(1, int(math.ceil(max(height, width) / 700.0)))
    small = cv2.resize(
        gray,
        (max(1, width // factor), max(1, height // factor)),
        interpolation=cv2.INTER_AREA,
    )
    source = np.clip(np.rint(small), 0, 255).astype(np.uint8)
    ink = cv2.Canny(source, 50, 150).astype(np.float32)
    if int(np.count_nonzero(ink > 0)) < max(20, int(min_line_px)):
        return 0.0, {"angle_deg": 0.0, "applied": False, "reason": "too little ink"}
    small_height, small_width = ink.shape
    centre = ((small_width - 1) / 2.0, (small_height - 1) / 2.0)

    def score(angle: float) -> float:
        matrix = cv2.getRotationMatrix2D(centre, angle, 1.0)
        rotated = cv2.warpAffine(
            ink,
            matrix,
            (small_width, small_height),
            flags=cv2.INTER_LINEAR,
            borderMode=cv2.BORDER_CONSTANT,
            borderValue=0.0,
        )
        return float(np.var(rotated.sum(axis=1, dtype=np.float64)))

    coarse_step = 0.25
    best_angle = 0.0
    best_score = -1.0
    for candidate in np.arange(
        -max_angle_deg, max_angle_deg + coarse_step * 0.5, coarse_step
    ):
        value = score(float(candidate))
        if value > best_score:
            best_score = value
            best_angle = float(candidate)
    fine_step = 0.02
    start = best_angle - coarse_step
    stop = best_angle + coarse_step
    for candidate in np.arange(start, stop + fine_step * 0.5, fine_step):
        value = score(float(candidate))
        if value > best_score:
            best_score = value
            best_angle = float(candidate)
    if abs(best_angle) < min_angle_deg:
        best_angle = 0.0
    return best_angle, {
        "angle_deg": round(best_angle, 4),
        "applied": abs(best_angle) >= min_angle_deg,
        "projection_variance": round(best_score, 3),
        "downscale_factor": factor,
    }


def deskew(
    gray: np.ndarray,
    *,
    max_angle_deg: float,
    min_angle_deg: float,
    min_line_px: int,
    angle_deg: float | None = None,
) -> tuple[np.ndarray, dict[str, Any]]:
    if angle_deg is None:
        angle, info = estimate_skew_angle(
            gray,
            max_angle_deg=max_angle_deg,
            min_angle_deg=min_angle_deg,
            min_line_px=min_line_px,
        )
    else:
        angle = float(angle_deg)
        info = {"line_count": 0, "angle_deg": round(angle, 4), "applied": True}
    if not info["applied"] or abs(angle) < 1e-9:
        return gray, {**info, "rotated": False}
    height, width = gray.shape
    centre = ((width - 1) / 2.0, (height - 1) / 2.0)
    matrix = cv2.getRotationMatrix2D(centre, angle, 1.0)
    border = float(
        np.median(
            np.concatenate(
                [gray[0, :], gray[-1, :], gray[:, 0], gray[:, -1]]
            )
        )
    )
    out = cv2.warpAffine(
        gray,
        matrix,
        (width, height),
        flags=cv2.INTER_LINEAR,
        borderMode=cv2.BORDER_CONSTANT,
        borderValue=border,
    )
    return out, {**info, "rotated": True, "border_luminance": round(border, 2)}


def _order_quad(points: np.ndarray) -> np.ndarray:
    pts = points.reshape(4, 2).astype(np.float32)
    sums = pts.sum(axis=1)
    diffs = pts[:, 0] - pts[:, 1]
    ordered = np.stack(
        [
            pts[np.argmin(sums)],
            pts[np.argmax(diffs)],
            pts[np.argmax(sums)],
            pts[np.argmin(diffs)],
        ]
    )
    return ordered


def detect_page_quad(
    gray: np.ndarray, *, min_area_fraction: float = 0.5
) -> tuple[np.ndarray | None, dict[str, Any]]:
    """Detect the photographed page as the largest near-rectangular contour.

    Returns four points in source pixels ordered top-left, top-right,
    bottom-right, bottom-left. A page that already fills the frame (clean
    render) normally has no background ring and yields ``None``.
    """
    height, width = gray.shape
    factor = max(1, int(math.ceil(max(height, width) / 1000.0)))
    small = cv2.resize(
        gray,
        (max(1, width // factor), max(1, height // factor)),
        interpolation=cv2.INTER_AREA,
    )
    small = np.clip(np.rint(small), 0, 255).astype(np.uint8)
    blurred = cv2.GaussianBlur(small, (0, 0), 2.0, borderType=cv2.BORDER_REPLICATE)
    _, binary = cv2.threshold(blurred, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
    binary = cv2.morphologyEx(
        binary, cv2.MORPH_CLOSE, np.ones((5, 5), np.uint8)
    )
    contours, _ = cv2.findContours(
        binary, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE
    )
    if not contours:
        return None, {"applied": False, "reason": "no contour"}
    contours = sorted(contours, key=cv2.contourArea, reverse=True)[:5]
    minimum_area = float(min_area_fraction) * small.shape[0] * small.shape[1]
    for contour in contours:
        area = float(cv2.contourArea(contour))
        if area < minimum_area:
            continue
        perimeter = cv2.arcLength(contour, True)
        approx = cv2.approxPolyDP(contour, 0.02 * perimeter, True)
        if len(approx) == 4 and cv2.isContourConvex(approx):
            area_fraction = area / (small.shape[0] * small.shape[1])
            if area_fraction >= 0.98:
                return None, {
                    "applied": False,
                    "reason": "page fills frame",
                    "area_fraction": round(area_fraction, 4),
                }
            quad = _order_quad(approx) * float(factor)
            quad[:, 0] = np.clip(quad[:, 0], 0, width - 1)
            quad[:, 1] = np.clip(quad[:, 1], 0, height - 1)
            return quad, {
                "applied": True,
                "area_fraction": round(area_fraction, 4),
            }
    return None, {"applied": False, "reason": "no quadrilateral"}


def correct_perspective(
    gray: np.ndarray,
    *,
    min_area_fraction: float,
    corners: Sequence[Sequence[float]] | None = None,
) -> tuple[np.ndarray, dict[str, Any]]:
    height, width = gray.shape
    if corners is None:
        quad, info = detect_page_quad(gray, min_area_fraction=min_area_fraction)
        if quad is None:
            return gray, {**info, "warped": False}
    else:
        quad = _order_quad(np.asarray(corners, dtype=np.float32))
        info = {"applied": True, "area_fraction": None}
    destination = np.array(
        [
            [0.0, 0.0],
            [width - 1.0, 0.0],
            [width - 1.0, height - 1.0],
            [0.0, height - 1.0],
        ],
        dtype=np.float32,
    )
    matrix = cv2.getPerspectiveTransform(quad.astype(np.float32), destination)
    border = float(
        np.median(np.concatenate([gray[0, :], gray[-1, :], gray[:, 0], gray[:, -1]]))
    )
    out = cv2.warpPerspective(
        gray,
        matrix,
        (width, height),
        flags=cv2.INTER_LINEAR,
        borderMode=cv2.BORDER_CONSTANT,
        borderValue=border,
    )
    return out, {**info, "warped": True, "quad": quad.round(2).tolist()}


def apply_clahe(
    gray: np.ndarray, *, clip_limit: float, tile_px: int
) -> tuple[np.ndarray, dict[str, Any]]:
    if clip_limit <= 0:
        raise ValueError("clip_limit must be positive")
    if tile_px < 2:
        raise ValueError("tile_px must be at least 2")
    height, width = gray.shape
    tiles_x = max(1, int(round(width / tile_px)))
    tiles_y = max(1, int(round(height / tile_px)))
    clahe = cv2.createCLAHE(
        clipLimit=float(clip_limit), tileGridSize=(tiles_x, tiles_y)
    )
    source = np.clip(np.rint(gray), 0, 255).astype(np.uint8)
    out = clahe.apply(source).astype(np.float32)
    return out, {
        "clip_limit": float(clip_limit),
        "tile_px": int(tile_px),
        "tile_grid": [tiles_x, tiles_y],
    }


def contrast_stretch(
    gray: np.ndarray, *, low_percentile: float, high_percentile: float
) -> tuple[np.ndarray, dict[str, Any]]:
    if not (0.0 <= low_percentile < high_percentile <= 100.0):
        raise ValueError("percentiles must satisfy 0 <= low < high <= 100")
    low = float(np.percentile(gray, low_percentile))
    high = float(np.percentile(gray, high_percentile))
    if high - low < 1.0:
        return gray, {
            "low": round(low, 3),
            "high": round(high, 3),
            "applied": False,
        }
    out = (gray - low) * (255.0 / (high - low))
    return out, {
        "low": round(low, 3),
        "high": round(high, 3),
        "applied": True,
    }


def denoise(
    gray: np.ndarray,
    *,
    method: str,
    size_px: int,
    sigma_color: float,
    sigma_space_px: float,
    strength: float,
) -> tuple[np.ndarray, dict[str, Any]]:
    source = np.clip(np.rint(gray), 0, 255).astype(np.uint8)
    if method == "median":
        out = cv2.medianBlur(source, _odd_at_least(size_px))
    elif method == "bilateral":
        out = cv2.bilateralFilter(
            source,
            d=max(1, int(round(sigma_space_px))),
            sigmaColor=float(sigma_color),
            sigmaSpace=float(sigma_space_px),
            borderType=cv2.BORDER_REPLICATE,
        )
    elif method == "nlmeans":
        out = cv2.fastNlMeansDenoising(
            source, None, float(strength), 7, 21
        )
    elif method == "gaussian":
        out = cv2.GaussianBlur(
            source,
            (0, 0),
            max(0.1, float(sigma_space_px)),
            borderType=cv2.BORDER_REPLICATE,
        )
    else:
        raise ValueError(
            "method must be one of 'median', 'bilateral', 'nlmeans', 'gaussian'"
        )
    return out.astype(np.float32), {
        "method": method,
        "size_px": int(size_px),
        "sigma_color": float(sigma_color),
        "sigma_space_px": float(sigma_space_px),
        "strength": float(strength),
    }


def binarize(
    gray: np.ndarray,
    *,
    method: str,
    block_px: int,
    constant: float,
    sauvola_k: float,
) -> tuple[np.ndarray, dict[str, Any]]:
    source = np.clip(np.rint(gray), 0, 255).astype(np.uint8)
    block = _odd_at_least(block_px)
    if method == "adaptive_gaussian":
        out = cv2.adaptiveThreshold(
            source,
            255,
            cv2.ADAPTIVE_THRESH_GAUSSIAN_C,
            cv2.THRESH_BINARY,
            block,
            float(constant),
        )
    elif method == "adaptive_mean":
        out = cv2.adaptiveThreshold(
            source,
            255,
            cv2.ADAPTIVE_THRESH_MEAN_C,
            cv2.THRESH_BINARY,
            block,
            float(constant),
        )
    elif method == "otsu":
        _, out = cv2.threshold(
            source, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU
        )
    elif method == "sauvola":
        from skimage.filters import threshold_sauvola

        threshold = threshold_sauvola(
            source.astype(np.float32) / 255.0,
            window_size=block,
            k=float(sauvola_k),
        )
        out = np.where(source.astype(np.float32) / 255.0 > threshold, 255, 0).astype(
            np.uint8
        )
    else:
        raise ValueError(
            "method must be one of 'adaptive_gaussian', 'adaptive_mean', "
            "'otsu', 'sauvola'"
        )
    return out.astype(np.float32), {
        "method": method,
        "block_px": int(block),
        "constant": float(constant),
        "sauvola_k": float(sauvola_k),
    }


def _identity(gray: np.ndarray) -> tuple[np.ndarray, dict[str, Any]]:
    return gray, {"identity": True}


TRANSFORMS: dict[str, _TransformSpec] = {
    "identity": _TransformSpec(
        _identity, {}, summary="Return the input unchanged."
    ),
    "flatten": _TransformSpec(
        flatten_illumination,
        {"sigma_pt": 120.0, "mode": "divide", "target": None},
        summary="Remove gradual illumination/vignetting.",
    ),
    "shadow": _TransformSpec(
        correct_shadow,
        {"kernel_pt": 60.0, "smooth_pt": 30.0, "max_gain": 2.5},
        summary="Remove local shadow with a clipped multiplicative gain.",
    ),
    "deskew": _TransformSpec(
        deskew,
        {
            "max_angle_deg": 8.0,
            "min_angle_deg": 0.15,
            "min_line_pt": 40.0,
            "angle_deg": None,
        },
        summary="Estimate and remove page skew.",
    ),
    "perspective": _TransformSpec(
        correct_perspective,
        {"min_area_fraction": 0.5, "corners": None},
        summary="Detect and rectify a photographed page quadrilateral.",
    ),
    "clahe": _TransformSpec(
        apply_clahe,
        {"clip_limit": 2.0, "tile_pt": 32.0},
        summary="Contrast-limited adaptive histogram equalisation.",
    ),
    "contrast": _TransformSpec(
        contrast_stretch,
        {"low_percentile": 1.0, "high_percentile": 99.0},
        summary="Robust percentile contrast stretch.",
    ),
    "denoise": _TransformSpec(
        denoise,
        {
            "method": "bilateral",
            "size_pt": 1.5,
            "sigma_color": 40.0,
            "sigma_space_pt": 3.0,
            "strength": 10.0,
        },
        summary="Median, bilateral, NL-means or Gaussian denoise.",
    ),
    "binarize": _TransformSpec(
        binarize,
        {
            "method": "adaptive_gaussian",
            "block_pt": 15.0,
            "constant": 10.0,
            "sauvola_k": 0.2,
        },
        binary=True,
        summary="Adaptive, Otsu or Sauvola binarisation.",
    ),
}


def _resolve_parameters(
    name: str, values: Mapping[str, Any], scale: PageScale
) -> dict[str, Any]:
    """Resolve point-valued parameters to the pixel values the kernels use."""
    resolved = dict(values)
    if name == "flatten":
        resolved["sigma_px"] = max(0.5, scale.px_float(resolved.pop("sigma_pt")))
    elif name == "shadow":
        resolved["kernel_px"] = scale.px(resolved.pop("kernel_pt"))
        resolved["smooth_px"] = max(0.5, scale.px_float(resolved.pop("smooth_pt")))
    elif name == "deskew":
        resolved["min_line_px"] = scale.px(resolved.pop("min_line_pt"))
    elif name == "clahe":
        resolved["tile_px"] = scale.px(resolved.pop("tile_pt"))
    elif name == "denoise":
        resolved["size_px"] = scale.px(resolved.pop("size_pt"))
        resolved["sigma_space_px"] = max(
            0.5, scale.px_float(resolved.pop("sigma_space_pt"))
        )
    elif name == "binarize":
        resolved["block_px"] = _odd_at_least(scale.px(resolved.pop("block_pt")))
    return resolved


def apply_step(image: np.ndarray, step: TransformStep, scale: PageScale) -> np.ndarray:
    return apply_step_with_info(image, step, scale).image


@dataclass(frozen=True)
class _Applied:
    image: np.ndarray
    info: dict[str, Any]


def apply_step_with_info(
    image: np.ndarray, step: TransformStep, scale: PageScale
) -> _Applied:
    spec = TRANSFORMS[step.name]
    values = step.resolved()
    pixel_values = _resolve_parameters(step.name, values, scale)
    rgb, luminance = _prepare(image)
    if step.name == "identity":
        return _Applied(image.copy(), {"identity": True})
    transformed, info = spec.function(luminance, **pixel_values)
    info = {**info, "points": {key: value for key, value in values.items()}}
    return _Applied(
        _finish(rgb, luminance, transformed, binary=spec.binary), info
    )


def apply_pipeline(
    image: np.ndarray, steps: Iterable[TransformStep], scale: PageScale
) -> PipelineResult:
    current = image
    results: list[StepResult] = []
    for step in steps:
        applied = apply_step_with_info(current, step, scale)
        current = applied.image
        results.append(
            StepResult(
                name=step.name,
                params=dict(step.params),
                info=applied.info,
            )
        )
    return PipelineResult(current, tuple(results))


def parse_step(text: str) -> TransformStep:
    """Parse ``name[:key=value,key=value]`` into a :class:`TransformStep`."""
    name, _, raw = text.partition(":")
    name = name.strip()
    if not name:
        raise ValueError("transform name must not be empty")
    params: dict[str, Any] = {}
    for item in (part.strip() for part in raw.split(",")):
        if not item:
            continue
        key, separator, value = item.partition("=")
        if not separator:
            raise ValueError(f"expected key=value in transform parameter {item!r}")
        key = key.strip()
        text_value = value.strip()
        if text_value.lower() in ("true", "false"):
            parsed: Any = text_value.lower() == "true"
        elif text_value.lower() in ("none", "null"):
            parsed = None
        else:
            try:
                parsed = int(text_value)
            except ValueError:
                try:
                    parsed = float(text_value)
                except ValueError:
                    parsed = text_value
        params[key] = parsed
    return TransformStep(name, params)
