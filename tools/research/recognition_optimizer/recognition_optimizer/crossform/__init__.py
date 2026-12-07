"""Deterministic cross-form evaluation harness.

The harness scores production prediction records against the frozen 38-form
cross-form ground truth. It never feeds ground truth into recognition; labels
and geometry are only read after predictions are fixed.
"""
from .dataset import (
    CrossformError, Dataset, FormEntry, PredictionSource, discover_predictions,
    load_dataset,
)
from .evaluate import (
    METRICS, DEFAULT_REGRESSION_METRICS, evaluate, load_baseline, build_baseline,
    compare_evaluation, load_evaluation, write_json,
)
from .validate import validate_against_reference

__all__ = [
    "CrossformError", "Dataset", "FormEntry", "PredictionSource",
    "discover_predictions", "load_dataset", "METRICS",
    "DEFAULT_REGRESSION_METRICS",
    "evaluate", "load_baseline", "build_baseline", "compare_evaluation",
    "load_evaluation", "write_json", "validate_against_reference",
]
