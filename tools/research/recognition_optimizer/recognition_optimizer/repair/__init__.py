"""Targeted multiline-label repair research module."""

from .multiline_labels import (
    MultilineRepair,
    RepairConfig,
    RepairField,
    apply_repairs,
    repair_multiline_labels,
)

__all__ = [
    "MultilineRepair",
    "RepairConfig",
    "RepairField",
    "apply_repairs",
    "repair_multiline_labels",
]
