"""Reproducible A/B/C/D recognition benchmark."""

from .registry import (
    DatasetEntry, DatasetRegistry, RegistryError, RunIndex, RunMismatch,
    RunReference, SPLITS, SPLIT_PURPOSES, build_registry, load_run_index,
)
from .metrics import compute_metrics, match_pairs, normalize_label
from .runs import (
    FieldGroundTruth, InputError, Memory, PredictionRun, TextLine, Timing,
    load_field_ground_truth, load_prediction_run,
)
from .variants import (
    AssignmentEntry, AssignmentOutput, BenchmarkRunner, FormResult, ProxyResult,
    apply_assignments, load_assignments, load_preprocess, parse_assignment_payload,
    parse_preprocess_payload,
)
from .report import build_report, load_frozen_baseline, render_markdown, write_report

__all__ = [
    "AssignmentEntry", "AssignmentOutput", "BenchmarkRunner", "DatasetEntry",
    "DatasetRegistry", "FieldGroundTruth", "FormResult", "InputError", "Memory",
    "PredictionRun", "ProxyResult", "RegistryError", "RunIndex", "RunMismatch",
    "RunReference", "SPLITS", "SPLIT_PURPOSES", "TextLine", "Timing",
    "apply_assignments", "build_registry", "build_report", "compute_metrics",
    "load_assignments", "load_field_ground_truth", "load_frozen_baseline",
    "load_preprocess", "load_prediction_run", "load_run_index", "match_pairs",
    "normalize_label", "parse_assignment_payload", "parse_preprocess_payload",
    "render_markdown", "write_report",
]
