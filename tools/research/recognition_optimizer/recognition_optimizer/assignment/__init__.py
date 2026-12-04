"""Global label assignment reference (cost model + capacitated global solver)."""

from .cost import CostWeights, page_pair_costs, pair_cost, relation_evidence
from .evaluate import evaluate, match_production, production_assignments
from .global_solver import SolverConfig, solve_document
from .model import (
    Assignment,
    AssignmentResult,
    PageAssignment,
    PairCost,
    PairEvidence,
    TextObservation,
)
from .sources import (
    candidate_labels_from_gt,
    extract_text_layer,
    load_prediction,
    load_reference,
    observations_from_lines,
    ocr_control_observations,
    production_fields,
    structures_from_reference,
)
from .structure import PageStructure, Cell, Rule
from .text import canonical_text, display_text, is_heading_like, is_value_like

__all__ = [
    "Assignment",
    "AssignmentResult",
    "Cell",
    "CostWeights",
    "PageAssignment",
    "PageStructure",
    "PairCost",
    "PairEvidence",
    "Rule",
    "SolverConfig",
    "TextObservation",
    "candidate_labels_from_gt",
    "canonical_text",
    "display_text",
    "evaluate",
    "extract_text_layer",
    "is_heading_like",
    "is_value_like",
    "load_prediction",
    "load_reference",
    "match_production",
    "observations_from_lines",
    "ocr_control_observations",
    "page_pair_costs",
    "pair_cost",
    "production_assignments",
    "production_fields",
    "relation_evidence",
    "solve_document",
    "structures_from_reference",
]
