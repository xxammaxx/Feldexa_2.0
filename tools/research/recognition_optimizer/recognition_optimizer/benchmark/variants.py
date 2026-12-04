"""A/B/C/D variant wiring for the recognition benchmark.

Variant definitions (this task; module names in the sibling briefs differ):

* **A** — the frozen production run, loaded unchanged.
* **AB / AC / ABC** — explicit composition arms. AB is A detections plus B
  labels; AC is A field metrics plus the C proxy; ABC is B field metrics plus
  the C proxy. C is proxy-only and can never change field labels, so AC and
  ABC record their field metrics as equivalent to A and B by construction.
* **B** — production detections plus a Python global label assignment. The
  benchmark consumes either a ``*.assignments.json`` artifact (contract below)
  or, when an observations file exists, a ``recognition_optimizer.assignment``
  ``benchmark_api.assign_document`` engine. Missing either input is reported as
  ``NOT_RUN`` with the exact missing input, never guessed.
* **C** — a pre-processing experiment report. It is proxy-only: the report
  must declare ``evidenceClass: "PROXY"`` and must not claim Android OCR
  results. C never produces field metrics.
* **D** — the combination of variants that measured better on development
  data only. Without a development improvement D equals A. Holdout results
  are never consulted for selection.
"""
from __future__ import annotations

import dataclasses
import importlib
import json
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any, Iterable, Sequence

from ..schema import Suggestion
from .metrics import compute_metrics, rate
from .registry import DatasetRegistry, DatasetEntry, RunIndex, RunReference, VARIANTS
from .runs import (
    FieldGroundTruth, InputError, Memory, PredictionRun, Timing,
    load_field_ground_truth, load_prediction_run,
)

ASSIGNMENT_STATUS = ("assigned", "unresolved", "ambiguous")
COMPOSITES = {"AB": ("A", "B"), "AC": ("A", "C"), "ABC": ("A", "B", "C")}
ALL_VARIANTS = ("A", "B", "C", "D") + tuple(COMPOSITES)
PROXY_ONLY_VARIANTS = ("C",)
COMPOSITION = {
    "A": {"kind": "base", "components": ["A"],
          "fieldMetricsFrom": "A", "proxyFrom": None},
    "B": {"kind": "assignment", "components": ["A", "B"],
          "fieldMetricsFrom": "B", "proxyFrom": None},
    "C": {"kind": "proxy", "components": ["C"],
          "fieldMetricsFrom": None, "proxyFrom": "C"},
    "D": {"kind": "selection", "components": ["A"],
          "fieldMetricsFrom": "A", "proxyFrom": None},
    "AB": {"kind": "combination", "components": ["A", "B"],
           "fieldMetricsFrom": "B", "proxyFrom": None},
    "AC": {"kind": "combination", "components": ["A", "C"],
           "fieldMetricsFrom": "A", "proxyFrom": "C"},
    "ABC": {"kind": "combination", "components": ["A", "B", "C"],
            "fieldMetricsFrom": "B", "proxyFrom": "C"},
}
PROXY_EVIDENCE_CLASS = "PROXY"
FORBIDDEN_PROXY_METRIC_PREFIXES = ("android", "emulator", "ocr")


@dataclass(frozen=True)
class AssignmentEntry:
    observation_id: str | None
    field_id: str
    label_text: str | None
    status: str
    score: float
    evidence: dict[str, Any] = field(default_factory=dict)
    assignment_id: str | None = None


@dataclass
class AssignmentOutput:
    path_label: str
    engine_name: str
    engine_version: str
    form_id: str
    source_sha256: str
    assignments: list[AssignmentEntry]
    text_source: str | None = None

    def by_field(self) -> dict[str, AssignmentEntry]:
        return {item.field_id: item for item in self.assignments}


def _read_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise InputError(f"assignment input not found: {path.name}") from error
    except json.JSONDecodeError as error:
        raise InputError(f"assignment input is not JSON: {path.name}") from error


def parse_assignment_payload(payload: Any, *, path_label: str) -> AssignmentOutput:
    if not isinstance(payload, dict):
        raise InputError("assignment output must be an object")
    if payload.get("kind") != "rec-opt-assignment-output":
        raise InputError("assignment kind must be rec-opt-assignment-output")
    if payload.get("schemaVersion") != 1:
        raise InputError("assignment schemaVersion must be 1")
    raw_assignments = payload.get("assignments")
    if not isinstance(raw_assignments, list):
        raise InputError("assignment assignments must be a list")
    entries: list[AssignmentEntry] = []
    seen_fields: set[str] = set()
    seen_assignments: set[str] = set()
    for index, raw in enumerate(raw_assignments):
        if not isinstance(raw, dict):
            raise InputError(f"assignments[{index}] must be an object")
        field_id = raw.get("fieldId")
        if not isinstance(field_id, str) or not field_id:
            raise InputError(f"assignments[{index}].fieldId must be non-empty")
        if field_id in seen_fields:
            raise InputError(f"assignments[{index}] repeats fieldId {field_id}")
        seen_fields.add(field_id)
        assignment_id = raw.get("assignmentId")
        if assignment_id is not None:
            if not isinstance(assignment_id, str) or not assignment_id:
                raise InputError(f"assignments[{index}].assignmentId must be non-empty")
            if assignment_id in seen_assignments:
                raise InputError(
                    f"assignments[{index}] repeats assignmentId {assignment_id}")
            seen_assignments.add(assignment_id)
        observation_id = raw.get("observationId")
        if observation_id is not None and (
                not isinstance(observation_id, str) or not observation_id):
            raise InputError(f"assignments[{index}].observationId must be non-empty")
        status = raw.get("status")
        if status not in ASSIGNMENT_STATUS:
            raise InputError(f"assignments[{index}].status is invalid")
        label = raw.get("labelText")
        if label is not None and not isinstance(label, str):
            raise InputError(f"assignments[{index}].labelText must be a string or null")
        if status == "assigned" and (label is None or not label.strip()):
            raise InputError(f"assignments[{index}] assigned without labelText")
        score = raw.get("score", 0.0)
        if isinstance(score, bool) or not isinstance(score, (int, float)):
            raise InputError(f"assignments[{index}].score must be a number")
        evidence = raw.get("evidence", {})
        if not isinstance(evidence, dict):
            raise InputError(f"assignments[{index}].evidence must be an object")
        entries.append(AssignmentEntry(
            observation_id=observation_id, field_id=field_id, label_text=label,
            status=status, score=float(score), evidence=dict(evidence),
            assignment_id=assignment_id))
    form_id = payload.get("formId")
    source_sha = payload.get("sourceSha256")
    if not isinstance(form_id, str) or not form_id:
        raise InputError("assignment formId must be non-empty")
    if not isinstance(source_sha, str) or len(source_sha) != 64:
        raise InputError("assignment sourceSha256 must be 64 hex characters")
    engine = payload.get("engine")
    if not isinstance(engine, dict):
        raise InputError("assignment engine must be an object")
    if not isinstance(engine.get("name"), str) or not engine["name"]:
        raise InputError("assignment engine.name must be non-empty")
    if str(engine.get("version", "")) == "":
        raise InputError("assignment engine.version must be non-empty")
    text_source = payload.get("textSource")
    if text_source is not None and not isinstance(text_source, str):
        raise InputError("assignment textSource must be a string or null")
    return AssignmentOutput(
        path_label=path_label,
        engine_name=str(engine.get("name", "unknown")),
        engine_version=str(engine.get("version", "unknown")),
        form_id=form_id, source_sha256=source_sha, assignments=entries,
        text_source=text_source)


def load_assignments(directory: str | Path | None, entry: DatasetEntry
                     ) -> AssignmentOutput | None:
    if directory is None:
        return None
    root = Path(directory)
    for name in (f"{entry.form_id}.assignments.json", f"{entry.form_id}.json"):
        path = root / name
        if path.exists():
            output = parse_assignment_payload(_read_json(path), path_label=path.name)
            if output.form_id != entry.form_id:
                raise InputError(
                    f"{path.name}: formId {output.form_id} != {entry.form_id}")
            if output.source_sha256 != entry.source_sha256:
                raise InputError(f"{path.name}: source sha does not match the GT source")
            return output
    return None


def load_assignment_engine():
    """Return the optional assignment engine module, or None.

    The module contract is ``benchmark_api.assign_document(request) -> dict``
    returning a payload accepted by :func:`parse_assignment_payload`.
    """
    try:
        return importlib.import_module(
            "recognition_optimizer.assignment.benchmark_api")
    except ModuleNotFoundError:
        return None


def load_observations(directory: str | Path | None, entry: DatasetEntry
                      ) -> dict[str, Any] | None:
    if directory is None:
        return None
    for name in (f"{entry.form_id}.observations.json",):
        path = Path(directory) / name
        if path.exists():
            payload = _read_json(path)
            if not isinstance(payload, dict):
                raise InputError(f"{name} must be an object")
            if payload.get("kind") != "rec-opt-observation-set":
                raise InputError(f"{name}: kind must be rec-opt-observation-set")
            if payload.get("formId") != entry.form_id:
                raise InputError(f"{name}: formId does not match")
            if payload.get("sourceSha256") != entry.source_sha256:
                raise InputError(f"{name}: source sha does not match the GT source")
            return payload
    return None


def apply_assignments(predictions: Sequence[Suggestion], output: AssignmentOutput
                      ) -> tuple[list[Suggestion], dict[str, int]]:
    by_field = output.by_field()
    known = {prediction.id for prediction in predictions}
    unknown = sorted(set(by_field) - known)
    if unknown:
        raise InputError(
            f"{output.path_label}: assignments name unknown field ids {unknown[:3]}")
    applied = unresolved = ambiguous = 0
    updated: list[Suggestion] = []
    for prediction in predictions:
        assignment = by_field.get(prediction.id)
        if assignment is None:
            updated.append(prediction)
            continue
        if assignment.status == "assigned":
            applied += 1
            updated.append(replace(
                prediction, label_text=(assignment.label_text or "").strip() or None))
        elif assignment.status == "unresolved":
            unresolved += 1
            updated.append(replace(prediction, label_text=None))
        else:
            ambiguous += 1
            updated.append(replace(prediction, label_text=None))
    return updated, {"applied": applied, "unresolved": unresolved,
                     "ambiguous": ambiguous,
                     "unlisted": len(predictions) - len(by_field)}


@dataclass
class ProxyPage:
    page_index: int
    transforms: list[dict[str, Any]]


@dataclass
class ProxyResult:
    path_label: str
    evidence_class: str
    pages: list[ProxyPage]
    selected_transforms: list[str]
    mean_metrics: dict[str, float]
    identity_metrics: dict[str, float]
    improved_over_identity: bool | None


def _numeric_metrics(metrics: Any, path: str) -> dict[str, float]:
    if not isinstance(metrics, dict) or not metrics:
        raise InputError(f"{path}.metrics must be a non-empty object")
    values: dict[str, float] = {}
    for key, value in metrics.items():
        lowered = str(key).lower()
        if any(lowered.startswith(prefix) for prefix in FORBIDDEN_PROXY_METRIC_PREFIXES):
            raise InputError(f"{path}.metrics.{key} claims OCR/Android evidence")
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise InputError(f"{path}.metrics.{key} must be a number")
        values[str(key)] = float(value)
    return values


def parse_preprocess_payload(payload: Any, *, path_label: str,
                             entry: DatasetEntry) -> ProxyResult:
    if not isinstance(payload, dict):
        raise InputError("preprocess report must be an object")
    if payload.get("kind") != "rec-opt-preprocess-report":
        raise InputError("preprocess kind must be rec-opt-preprocess-report")
    if payload.get("schemaVersion") != 1:
        raise InputError("preprocess schemaVersion must be 1")
    if payload.get("evidenceClass") != PROXY_EVIDENCE_CLASS:
        raise InputError(
            "preprocess report must declare evidenceClass PROXY; Android/OCR "
            "evidence is out of scope for variant C")
    if payload.get("formId") != entry.form_id:
        raise InputError("preprocess formId does not match the GT form")
    if payload.get("sourceSha256") != entry.source_sha256:
        raise InputError("preprocess source sha does not match the GT source")
    raw_pages = payload.get("pages")
    if not isinstance(raw_pages, list) or not raw_pages:
        raise InputError("preprocess pages must be a non-empty list")
    pages: list[ProxyPage] = []
    per_transform: dict[str, list[dict[str, float]]] = {}
    selected: set[str] = set()
    for index, raw in enumerate(raw_pages):
        if not isinstance(raw, dict):
            raise InputError(f"preprocess pages[{index}] must be an object")
        page_index = raw.get("pageIndex")
        if not isinstance(page_index, int) or page_index < 0:
            raise InputError(f"preprocess pages[{index}].pageIndex is invalid")
        raw_transforms = raw.get("transforms")
        if not isinstance(raw_transforms, list) or not raw_transforms:
            raise InputError(f"preprocess pages[{index}].transforms must be non-empty")
        transforms: list[dict[str, Any]] = []
        seen_ids: set[str] = set()
        for t_index, raw_transform in enumerate(raw_transforms):
            path = f"pages[{index}].transforms[{t_index}]"
            if not isinstance(raw_transform, dict):
                raise InputError(f"preprocess {path} must be an object")
            transform_id = raw_transform.get("id")
            if not isinstance(transform_id, str) or not transform_id:
                raise InputError(f"preprocess {path}.id must be non-empty")
            if transform_id in seen_ids:
                raise InputError(f"preprocess {path}.id {transform_id} is repeated")
            seen_ids.add(transform_id)
            metrics = _numeric_metrics(raw_transform.get("metrics"), f"preprocess {path}")
            if raw_transform.get("selected") is True:
                selected.add(transform_id)
            per_transform.setdefault(transform_id, []).append(metrics)
            transforms.append({"id": transform_id, "metrics": metrics,
                               "selected": bool(raw_transform.get("selected"))})
        pages.append(ProxyPage(page_index, transforms))
    mean_metrics = {
        transform_id: {key: sum(item[key] for item in rows) / len(rows)
                       for key in sorted(rows[0])}
        for transform_id, rows in sorted(per_transform.items())
    }
    identity = mean_metrics.get("identity")
    if identity is None:
        raise InputError("preprocess report needs an identity transform")
    selected_ids = sorted(selected)
    if not selected_ids:
        selected_ids = ["identity"]
    primary = "lineF1"
    improved: bool | None = None
    if all(primary in values for values in mean_metrics.values()):
        best = max(mean_metrics[transform_id][primary] for transform_id in selected_ids)
        improved = best > identity[primary]
    return ProxyResult(
        path_label=path_label, evidence_class=PROXY_EVIDENCE_CLASS, pages=pages,
        selected_transforms=selected_ids, mean_metrics=mean_metrics,
        identity_metrics=identity, improved_over_identity=improved)


def load_preprocess(directory: str | Path | None, entry: DatasetEntry
                    ) -> ProxyResult | None:
    if directory is None:
        return None
    for name in (f"{entry.form_id}.preprocess.json", f"{entry.form_id}.json"):
        path = Path(directory) / name
        if path.exists():
            return parse_preprocess_payload(_read_json(path), path_label=path.name,
                                            entry=entry)
    return None


@dataclass
class FormResult:
    variant: str
    form_id: str
    split: str
    status: str
    missing_input: str | None = None
    detail: str | None = None
    metrics: dict[str, Any] | None = None
    proxy: dict[str, Any] | None = None
    run: RunReference | None = None
    predictions: int | None = None
    labeled: int | None = None
    timing: Timing | None = None
    memory: Memory | None = None
    assignment: dict[str, Any] | None = None
    components: tuple[str, ...] = ()
    composition: dict[str, Any] | None = None
    equivalent_to: str | None = None

    def public(self) -> dict[str, Any]:
        block: dict[str, Any] = {
            "variant": self.variant, "formId": self.form_id, "split": self.split,
            "status": self.status,
            "missingInput": self.missing_input,
            "detail": self.detail,
        }
        if self.run is not None:
            block["run"] = self.run.public()
        if self.predictions is not None:
            block["predictions"] = {"count": self.predictions, "labeled": self.labeled}
        if self.metrics is not None:
            block["metrics"] = self.metrics
        if self.proxy is not None:
            block["proxy"] = self.proxy
        if self.assignment is not None:
            block["assignment"] = self.assignment
        if self.composition is not None:
            block["composition"] = self.composition
        if self.equivalent_to is not None:
            block["equivalentTo"] = self.equivalent_to
        if self.timing is not None:
            block["timing"] = dataclasses.asdict(self.timing)
        if self.memory is not None:
            block["memory"] = dataclasses.asdict(self.memory)
        return block


def _load_truth(registry: DatasetRegistry, gt_root: Path, entry: DatasetEntry
                ) -> FieldGroundTruth:
    return load_field_ground_truth(gt_root / entry.gt_relpath)


def _not_run(entry: DatasetEntry, variant: str, missing_input: str,
             detail: str | None = None, run: RunReference | None = None) -> FormResult:
    return FormResult(variant=variant, form_id=entry.form_id, split=entry.split,
                      status="NOT_RUN", missing_input=missing_input,
                      detail=detail, run=run)


def _evaluate_predictions(entry: DatasetEntry, variant: str, run: PredictionRun,
                          reference: RunReference, truth: FieldGroundTruth,
                          predictions: Sequence[Suggestion], baseline: Sequence[Suggestion] | None,
                          assignment: dict[str, Any] | None = None) -> FormResult:
    metrics = compute_metrics(
        truth, predictions, ocr_page_index=run.ocr_page_index,
        ocr_lines=run.ocr_lines, baseline=baseline)
    return FormResult(
        variant=variant, form_id=entry.form_id, split=entry.split, status="RUN",
        metrics=metrics, run=reference, predictions=len(predictions),
        labeled=sum(1 for item in predictions if item.label_text),
        timing=run.timing, memory=run.memory, assignment=assignment)


def aggregate_proxy(results: Sequence[FormResult]) -> dict[str, Any]:
    """Proxy-only aggregate: page/transform evidence, never field metrics."""
    running = [result for result in results
               if result.status == "RUN" and result.proxy is not None]
    line_values: dict[str, list[float]] = {}
    selected: dict[str, int] = {}
    improved = 0
    pages = 0
    for result in running:
        proxy = result.proxy or {}
        if proxy.get("improvedOverIdentity") is True:
            improved += 1
        pages += len(proxy.get("pages") or [])
        for name in proxy.get("selectedTransforms") or []:
            selected[name] = selected.get(name, 0) + 1
        for name, values in (proxy.get("meanMetrics") or {}).items():
            if "lineF1" in values:
                line_values.setdefault(name, []).append(float(values["lineF1"]))
    return {
        "kind": "PROXY",
        "evidenceClass": PROXY_EVIDENCE_CLASS,
        "forms": len(results),
        "formsRun": len(running),
        "formsNotRun": len(results) - len(running),
        "missingInputs": sorted({result.missing_input for result in results
                                 if result.status != "RUN" and result.missing_input}),
        "pages": pages,
        "improvedForms": improved,
        "selectedTransforms": {name: selected[name] for name in sorted(selected)},
        "meanLineF1": {
            name: round(sum(values) / len(values), 6)
            for name, values in sorted(line_values.items())},
    }


class BenchmarkRunner:
    def __init__(self, registry: DatasetRegistry, gt_root: str | Path,
                 run_index: RunIndex, *, assignment_dir: str | Path | None = None,
                 preprocess_dir: str | Path | None = None,
                 selection_margin: float = 0.0):
        self.registry = registry
        self.gt_root = Path(gt_root)
        self.run_index = run_index
        self.assignment_dir = assignment_dir
        self.preprocess_dir = preprocess_dir
        self.selection_margin = selection_margin

    # -- inputs ---------------------------------------------------------

    def _base(self, entry: DatasetEntry) -> tuple[PredictionRun | None, RunReference | None, FormResult | None]:
        reference = self.run_index.get(entry.form_id, "A")
        if reference is None:
            return None, None, _not_run(entry, "A", "run-index", "no A run for this form")
        if reference.source_sha256 != entry.source_sha256:
            return None, reference, _not_run(
                entry, "A", "source-sha", "run source sha differs from the GT source")
        run = load_prediction_run(reference.path)
        if run.form_id is not None and run.form_id != entry.form_id:
            return None, reference, _not_run(
                entry, "A", "form-id", f"run declares form {run.form_id}")
        if run.family is not None and run.family != entry.family:
            return None, reference, _not_run(
                entry, "A", "family", f"run declares family {run.family}")
        if run.split is not None and run.split != entry.split:
            return None, reference, _not_run(
                entry, "A", "split", f"run declares split {run.split}")
        if run.source_sha256 is not None and run.source_sha256 != entry.source_sha256:
            return None, reference, _not_run(
                entry, "A", "source-sha", "run file declares another source sha")
        return run, reference, None

    # -- variants -------------------------------------------------------

    def evaluate_a(self) -> dict[str, FormResult]:
        results: dict[str, FormResult] = {}
        for entry in self.registry.entries:
            truth = _load_truth(self.registry, self.gt_root, entry)
            run, reference, failure = self._base(entry)
            if failure is not None:
                results[entry.form_id] = failure
                continue
            results[entry.form_id] = _evaluate_predictions(
                entry, "A", run, reference, truth, run.predictions, None)
        return results

    def evaluate_b(self, a_results: dict[str, FormResult]) -> dict[str, FormResult]:
        """Variant B built from the loaded A predictions (not from metrics)."""
        results: dict[str, FormResult] = {}
        engine = None
        engine_error: str | None = None
        for entry in self.registry.entries:
            base = a_results.get(entry.form_id)
            if base is None or base.status != "RUN":
                results[entry.form_id] = _not_run(
                    entry, "B", "variant-A", "variant B needs a running A base")
                continue
            run, reference, failure = self._base(entry)
            if failure is not None:
                results[entry.form_id] = _not_run(
                    entry, "B", "variant-A", failure.detail, reference)
                continue
            truth = _load_truth(self.registry, self.gt_root, entry)
            assignment_output = None
            try:
                assignment_output = load_assignments(self.assignment_dir, entry)
                if assignment_output is None:
                    if engine is None and engine_error is None:
                        try:
                            engine = load_assignment_engine()
                        except Exception as error:  # noqa: BLE001
                            engine_error = f"{type(error).__name__}: {error}"
                    observations = load_observations(self.assignment_dir, entry)
                    if engine is not None and observations is not None:
                        try:
                            payload = engine.assign_document(observations)
                        except Exception as error:  # noqa: BLE001 - optional engine
                            raise InputError(
                                f"assignment engine failed: {type(error).__name__}: {error}"
                            ) from error
                        assignment_output = parse_assignment_payload(
                            payload, path_label=f"{entry.form_id}.engine.json")
                        if assignment_output.form_id != entry.form_id:
                            raise InputError("engine returned another formId")
                        if assignment_output.source_sha256 != entry.source_sha256:
                            raise InputError("engine returned another source sha")
            except InputError as error:
                results[entry.form_id] = _not_run(
                    entry, "B", "assignment-input", str(error), reference)
                continue
            if assignment_output is None:
                missing = ("recognition_optimizer.assignment.benchmark_api or "
                           f"{entry.form_id}.assignments.json")
                results[entry.form_id] = _not_run(
                    entry, "B", missing, engine_error, reference)
                continue
            try:
                updated, stats = apply_assignments(run.predictions, assignment_output)
            except InputError as error:
                results[entry.form_id] = _not_run(
                    entry, "B", "assignment-input", str(error), reference)
                continue
            results[entry.form_id] = _evaluate_predictions(
                entry, "B", run, reference, truth, updated, run.predictions,
                assignment={"engine": assignment_output.engine_name,
                            "engineVersion": assignment_output.engine_version,
                            "file": assignment_output.path_label,
                            "textSource": assignment_output.text_source,
                            **stats})
        return results

    def evaluate_c(self) -> dict[str, FormResult]:
        results: dict[str, FormResult] = {}
        for entry in self.registry.entries:
            try:
                proxy = load_preprocess(self.preprocess_dir, entry)
            except InputError as error:
                results[entry.form_id] = _not_run(
                    entry, "C", "preprocess-input", str(error))
                continue
            if proxy is None:
                results[entry.form_id] = _not_run(
                    entry, "C", f"{entry.form_id}.preprocess.json",
                    "no proxy pre-processing report")
                continue
            results[entry.form_id] = FormResult(
                variant="C", form_id=entry.form_id, split=entry.split, status="RUN",
                proxy={
                    "evidenceClass": proxy.evidence_class,
                    "pathLabel": proxy.path_label,
                    "pages": [{"pageIndex": page.page_index, "transforms": page.transforms}
                              for page in proxy.pages],
                    "selectedTransforms": proxy.selected_transforms,
                    "meanMetrics": {key: {metric: round(value, 6)
                                          for metric, value in sorted(metrics.items())}
                                    for key, metrics in sorted(proxy.mean_metrics.items())},
                    "identityMetrics": {metric: round(value, 6)
                                        for metric, value in sorted(proxy.identity_metrics.items())},
                    "improvedOverIdentity": proxy.improved_over_identity,
                })
        return results

    # -- compositions ---------------------------------------------------

    def _compose(self, entry: DatasetEntry, variant: str, source: FormResult,
                 *, missing: str | None = None, proxy: dict[str, Any] | None = None,
                 detail: str | None = None,
                 equivalent_to: str | None = None) -> FormResult:
        if source.status != "RUN":
            return _not_run(entry, variant, missing or source.missing_input or "variant",
                            source.detail, source.run)
        composition = dict(COMPOSITION[variant])
        composition["components"] = list(COMPOSITION[variant]["components"])
        composition["proxyFrom"] = "C" if proxy is not None else None
        composition["equivalentTo"] = equivalent_to
        return FormResult(
            variant=variant, form_id=entry.form_id, split=entry.split, status="RUN",
            metrics=source.metrics, run=source.run, predictions=source.predictions,
            labeled=source.labeled, timing=source.timing, memory=source.memory,
            assignment=source.assignment, proxy=proxy, detail=detail,
            components=tuple(composition["components"]), composition=composition,
            equivalent_to=equivalent_to)

    def compose_ab(self, a_results: dict[str, FormResult],
                   b_results: dict[str, FormResult]) -> dict[str, FormResult]:
        """A detections plus B labels, recorded as its own composition arm."""
        results: dict[str, FormResult] = {}
        for entry in self.registry.entries:
            base = a_results.get(entry.form_id)
            if base is None or base.status != "RUN":
                results[entry.form_id] = _not_run(
                    entry, "AB", "variant-A", "A+B needs a running A base")
                continue
            b_result = b_results.get(entry.form_id)
            if b_result is None or b_result.status != "RUN":
                results[entry.form_id] = _not_run(
                    entry, "AB", "variant-B",
                    b_result.detail if b_result is not None else "B did not run",
                    b_result.run if b_result is not None else base.run)
                continue
            results[entry.form_id] = self._compose(
                entry, "AB", b_result, detail="A detections relabelled by B",
                equivalent_to="B")
        return results

    def compose_ac(self, a_results: dict[str, FormResult],
                   c_results: dict[str, FormResult]) -> dict[str, FormResult]:
        """A field metrics plus the C proxy; C cannot change labels."""
        results: dict[str, FormResult] = {}
        for entry in self.registry.entries:
            base = a_results.get(entry.form_id)
            if base is None or base.status != "RUN":
                results[entry.form_id] = _not_run(
                    entry, "AC", "variant-A", "A+C needs a running A base")
                continue
            c_result = c_results.get(entry.form_id)
            if c_result is None or c_result.status != "RUN":
                results[entry.form_id] = _not_run(
                    entry, "AC", "variant-C",
                    c_result.detail if c_result is not None else "C did not run")
                continue
            results[entry.form_id] = self._compose(
                entry, "AC", base, proxy=c_result.proxy,
                detail="C proxy attached; C cannot change field labels",
                equivalent_to="A")
        return results

    def compose_abc(self, b_results: dict[str, FormResult],
                    c_results: dict[str, FormResult]) -> dict[str, FormResult]:
        """B field metrics plus the C proxy, recorded as A+B+C."""
        results: dict[str, FormResult] = {}
        for entry in self.registry.entries:
            b_result = b_results.get(entry.form_id)
            if b_result is None or b_result.status != "RUN":
                results[entry.form_id] = _not_run(
                    entry, "ABC", "variant-B",
                    b_result.detail if b_result is not None else "B did not run")
                continue
            c_result = c_results.get(entry.form_id)
            if c_result is None or c_result.status != "RUN":
                results[entry.form_id] = _not_run(
                    entry, "ABC", "variant-C",
                    c_result.detail if c_result is not None else "C did not run")
                continue
            results[entry.form_id] = self._compose(
                entry, "ABC", b_result, proxy=c_result.proxy,
                detail="A+B labels plus C proxy; C cannot change field labels",
                equivalent_to="B")
        return results

    # -- selection ------------------------------------------------------

    @staticmethod
    def _metric_score(metrics: dict[str, Any]) -> tuple[float, float]:
        f1 = float(metrics["labels"]["f1"])
        fully = float(metrics["counts"]["fullyCorrect"]["rate"]["value"])
        return (f1, fully)

    def _development_forms(self) -> list[DatasetEntry]:
        return self.registry.selectable_entries()

    def _b_improved(self, a_results: dict[str, FormResult],
                    b_results: dict[str, FormResult]) -> tuple[bool, list[str]]:
        wins: list[str] = []
        checked = 0
        development = self._development_forms()
        for entry in development:
            a = a_results.get(entry.form_id)
            b = b_results.get(entry.form_id)
            if a is None or b is None or a.status != "RUN" or b.status != "RUN":
                continue
            checked += 1
            a_f1, a_fully = self._metric_score(a.metrics)
            b_f1, b_fully = self._metric_score(b.metrics)
            if b_f1 > a_f1 + self.selection_margin or (
                b_f1 == a_f1 and b_fully > a_fully + self.selection_margin):
                wins.append(entry.form_id)
        return (checked > 0 and len(wins) == checked), wins

    def _c_improved(self, c_results: dict[str, FormResult]) -> tuple[bool, list[str]]:
        wins: list[str] = []
        checked = 0
        development = self._development_forms()
        for entry in development:
            result = c_results.get(entry.form_id)
            if result is None or result.status != "RUN" or result.proxy is None:
                continue
            checked += 1
            if result.proxy.get("improvedOverIdentity") is True:
                wins.append(entry.form_id)
        return (checked > 0 and len(wins) == checked), wins

    def evaluate_d(self, a_results: dict[str, FormResult],
                   b_results: dict[str, FormResult],
                   c_results: dict[str, FormResult]) -> tuple[dict[str, FormResult], dict[str, Any]]:
        development = self._development_forms()
        for entry in development:
            self.registry.assert_split_allowed(entry.form_id, "development-tuning")
        b_ok, b_wins = self._b_improved(a_results, b_results)
        c_ok, c_wins = self._c_improved(c_results)
        development_ids = [entry.form_id for entry in self._development_forms()]
        b_checked = sorted(
            form_id for form_id in development_ids
            if b_results.get(form_id) is not None
            and b_results[form_id].status == "RUN"
            and a_results.get(form_id) is not None
            and a_results[form_id].status == "RUN")
        c_checked = sorted(
            form_id for form_id in development_ids
            if c_results.get(form_id) is not None
            and c_results[form_id].status == "RUN")
        selection = {
            "policy": "development-only; strict improvement over A",
            "margin": self.selection_margin,
            "selectionSplits": ["development"],
            "holdoutConsulted": False,
            "developmentForms": development_ids,
            "bDevelopmentFormsChecked": b_checked,
            "cDevelopmentFormsChecked": c_checked,
            "bEligible": b_ok, "bDevelopmentWins": sorted(b_wins),
            "cEligible": c_ok, "cDevelopmentWins": sorted(c_wins),
            "selected": [name for name, ok in (("B", b_ok), ("C", c_ok)) if ok],
        }
        results: dict[str, FormResult] = {}
        for entry in self.registry.entries:
            base = a_results.get(entry.form_id)
            if base is None or base.status != "RUN":
                results[entry.form_id] = _not_run(
                    entry, "D", "variant-A", "variant D needs a running A base")
                continue
            c_result = c_results.get(entry.form_id)
            proxy = (c_result.proxy if c_ok and c_result is not None
                     and c_result.status == "RUN" else None)
            if b_ok:
                b = b_results.get(entry.form_id)
                if b is not None and b.status == "RUN":
                    composition = dict(COMPOSITION["D"])
                    composition.update(
                        {"components": ["A", "B"] + (["C"] if c_ok else []),
                         "fieldMetricsFrom": "B",
                         "proxyFrom": "C" if proxy is not None else None,
                         "selected": list(selection["selected"])})
                    results[entry.form_id] = FormResult(
                        variant="D", form_id=entry.form_id, split=entry.split,
                        status="RUN", metrics=b.metrics, run=b.run,
                        predictions=b.predictions, labeled=b.labeled,
                        timing=b.timing, memory=b.memory,
                        assignment={"selectedFrom": "B",
                                    "bAssignment": b.assignment},
                        proxy=proxy,
                        components=tuple(composition["components"]),
                        composition=composition,
                        equivalent_to="B",
                        detail="B selected on development data"
                        + ("; C proxy attached" if proxy is not None else ""))
                    continue
            composition = dict(COMPOSITION["D"])
            composition.update(
                {"components": ["A"] + (["C"] if c_ok and proxy is not None else []),
                 "fieldMetricsFrom": "A",
                 "proxyFrom": "C" if proxy is not None else None,
                 "selected": list(selection["selected"])})
            results[entry.form_id] = FormResult(
                variant="D", form_id=entry.form_id, split=entry.split,
                status="RUN", metrics=base.metrics, run=base.run,
                predictions=base.predictions, labeled=base.labeled,
                timing=base.timing, memory=base.memory,
                proxy=proxy, components=tuple(composition["components"]),
                composition=composition, equivalent_to="A",
                detail=("A retained; C is proxy-only and cannot change field labels"
                        if c_ok and not b_ok else
                        "A retained; no development improvement" if not b_ok else
                        "A retained; B result unavailable for this form"))
        return results, selection

    # -- aggregates -----------------------------------------------------

    @staticmethod
    def aggregate(results: Sequence[FormResult]) -> dict[str, Any]:
        running = [result for result in results if result.status == "RUN" and result.metrics]
        block: dict[str, Any] = {
            "forms": len(results), "formsRun": len(running),
            "formsNotRun": len(results) - len(running),
            "missingInputs": sorted({result.missing_input for result in results
                                     if result.status != "RUN" and result.missing_input}),
        }
        sums = {
            "predictions": 0, "gtFields": 0, "matched": 0,
            "labelAccurate": 0, "labelLabeled": 0,
            "coverageClaims": 0, "coverageRequired": 0,
            "recallCorrect": 0, "recallRequired": 0,
            "precisionCorrect": 0, "precisionClaims": 0,
            "exact": 0, "normalized": 0, "verifiable": 0,
            "tpAgnostic": 0, "tpSameType": 0,
            "fullyCorrect": 0, "missingGt": 0, "falsePredictions": 0,
            "ambiguous": 0, "matchedClaims": 0, "typeCorrect": 0,
        }
        cer_edits = cer_denominator = 0
        wer_edits = wer_denominator = 0
        ocr_forms = 0
        import_ms = analysis_ms = production_ms = control_ms = total_ms = 0.0
        timing_forms = 0
        peak_bytes: int | None = None
        for result in running:
            metrics = result.metrics
            labels = metrics["labels"]
            sums["predictions"] += metrics["predictions"]["count"]
            sums["gtFields"] += metrics["matching"]["gtFields"]
            sums["matched"] += metrics["matching"]["matchedPairs"]
            sums["labelAccurate"] += labels["accuracy"]["numerator"]
            sums["labelLabeled"] += labels["accuracy"]["denominator"]
            sums["coverageClaims"] += labels["coverage"]["numerator"]
            sums["coverageRequired"] += labels["coverage"]["denominator"]
            sums["recallCorrect"] += labels["endToEndRecall"]["numerator"]
            sums["recallRequired"] += labels["endToEndRecall"]["denominator"]
            sums["precisionCorrect"] += labels["precision"]["numerator"]
            sums["precisionClaims"] += labels["precision"]["denominator"]
            sums["exact"] += labels["exactMatch"]["numerator"]
            sums["normalized"] += labels["normalizedMatch"]["numerator"]
            sums["verifiable"] += labels["exactMatch"]["denominator"]
            sums["tpAgnostic"] += metrics["detection"]["typeAgnostic"]["tp"]
            sums["tpSameType"] += metrics["detection"]["sameType"]["tp"]
            sums["fullyCorrect"] += metrics["counts"]["fullyCorrect"]["count"]
            sums["missingGt"] += metrics["counts"]["gtMissing"]["numerator"]
            sums["falsePredictions"] += metrics["counts"]["falsePredictions"]["numerator"]
            sums["ambiguous"] += metrics["counts"]["ambiguousLabelClaims"]["numerator"]
            sums["matchedClaims"] += metrics["counts"]["ambiguousLabelClaims"]["denominator"]
            sums["typeCorrect"] += metrics["types"]["correct"]
            ocr = metrics["ocr"]
            if ocr["status"] == "RUN":
                ocr_forms += 1
                cer_edits += ocr["cer"]["edits"]
                cer_denominator += ocr["cer"]["denominator"]
                wer_edits += ocr["wer"]["edits"]
                wer_denominator += ocr["wer"]["denominator"]
            if result.timing is not None:
                values = (result.timing.import_ms, result.timing.analysis_ms,
                          result.timing.production_analysis_ms, result.timing.ocr_control_ms,
                          result.timing.total_ms)
                if all(value is not None for value in values):
                    timing_forms += 1
                    import_ms += values[0]
                    analysis_ms += values[1]
                    production_ms += values[2]
                    control_ms += values[3]
                    total_ms += values[4]
            if result.memory is not None:
                candidates = [value for value in (
                    result.memory.after_peak_bytes, result.memory.after_resident_bytes)
                    if value is not None]
                if candidates:
                    peak_bytes = max(peak_bytes or 0, max(candidates))
        precision = rate(sums["precisionCorrect"], sums["precisionClaims"])
        recall = rate(sums["recallCorrect"], sums["recallRequired"])
        precision_value = (sums["precisionCorrect"] / sums["precisionClaims"]
                           if sums["precisionClaims"] else 0.0)
        recall_value = (sums["recallCorrect"] / sums["recallRequired"]
                        if sums["recallRequired"] else 0.0)
        f1 = 0.0 if precision_value + recall_value == 0 else (
            2 * precision_value * recall_value / (precision_value + recall_value))
        block["labels"] = {
            "accuracy": rate(sums["labelAccurate"], sums["labelLabeled"]),
            "coverage": rate(sums["coverageClaims"], sums["coverageRequired"]),
            "endToEndRecall": recall,
            "precision": precision,
            "f1": round(f1, 6),
            "exactMatch": rate(sums["exact"], sums["verifiable"]),
            "normalizedMatch": rate(sums["normalized"], sums["verifiable"]),
        }
        block["detection"] = {
            "typeAgnostic": {
                "tp": sums["tpAgnostic"],
                "fp": sums["predictions"] - sums["tpAgnostic"],
                "fn": sums["gtFields"] - sums["tpAgnostic"],
                "precision": rate(sums["tpAgnostic"], sums["predictions"]),
                "recall": rate(sums["tpAgnostic"], sums["gtFields"]),
            },
            "sameType": {
                "tp": sums["tpSameType"],
                "fp": sums["predictions"] - sums["tpSameType"],
                "fn": sums["gtFields"] - sums["tpSameType"],
                "precision": rate(sums["tpSameType"], sums["predictions"]),
                "recall": rate(sums["tpSameType"], sums["gtFields"]),
            },
        }
        for name, values in block["detection"].items():
            p = (values["tp"] / (values["tp"] + values["fp"])
                 if values["tp"] + values["fp"] else 0.0)
            r = (values["tp"] / (values["tp"] + values["fn"])
                 if values["tp"] + values["fn"] else 0.0)
            values["f1"] = 0.0 if p + r == 0 else round(2 * p * r / (p + r), 6)
        block["types"] = {
            "matched": sums["matched"], "correct": sums["typeCorrect"],
            "accuracy": rate(sums["typeCorrect"], sums["matched"]),
        }
        block["counts"] = {
            "gtFields": sums["gtFields"], "matched": sums["matched"],
            "missingGt": rate(sums["missingGt"], sums["gtFields"]),
            "falsePredictions": rate(sums["falsePredictions"], sums["predictions"]),
            "ambiguousLabelClaims": rate(sums["ambiguous"], sums["matchedClaims"]),
            "fullyCorrect": {"count": sums["fullyCorrect"],
                             "denominator": sums["gtFields"],
                             "rate": rate(sums["fullyCorrect"], sums["gtFields"])},
        }
        block["ocr"] = (
            {"status": "RUN", "forms": ocr_forms,
             "cer": {"value": round(cer_edits / max(1, cer_denominator), 6),
                     "edits": cer_edits, "denominator": max(1, cer_denominator)},
             "wer": {"value": round(wer_edits / max(1, wer_denominator), 6),
                     "edits": wer_edits, "denominator": max(1, wer_denominator)}}
            if ocr_forms else {"status": "NOT_RUN", "forms": 0})
        block["resources"] = {
            "timingForms": timing_forms,
            "importMs": round(import_ms, 3) if timing_forms else None,
            "analysisMs": round(analysis_ms, 3) if timing_forms else None,
            "productionAnalysisMs": round(production_ms, 3) if timing_forms else None,
            "ocrControlMs": round(control_ms, 3) if timing_forms else None,
            "totalMs": round(total_ms, 3) if timing_forms else None,
            "peakResidentBytes": peak_bytes,
        }
        by_split: dict[str, Any] = {}
        for split in ("development", "validation", "holdout"):
            subset = [result for result in running if result.split == split]
            by_split[split] = {
                "formsRun": len(subset),
                "labelAccuracy": rate(
                    sum(result.metrics["labels"]["accuracy"]["numerator"] for result in subset),
                    sum(result.metrics["labels"]["accuracy"]["denominator"] for result in subset)),
                "fullyCorrect": rate(
                    sum(result.metrics["counts"]["fullyCorrect"]["count"] for result in subset),
                    sum(result.metrics["counts"]["fullyCorrect"]["denominator"] for result in subset)),
            }
        block["bySplit"] = by_split
        return block

    def run(self, variants: Iterable[str] = ALL_VARIANTS) -> dict[str, Any]:
        requested = tuple(dict.fromkeys(variants))
        unknown = [name for name in requested if name not in ALL_VARIANTS]
        if unknown:
            raise InputError(f"unknown variants: {unknown}")
        a_results = self.evaluate_a()
        needs_b = any(name in requested for name in ("B", "AB", "ABC", "D"))
        needs_c = any(name in requested for name in ("C", "AC", "ABC", "D"))
        b_results = self.evaluate_b(a_results) if needs_b else {}
        c_results = self.evaluate_c() if needs_c else {}
        d_results: dict[str, FormResult] = {}
        ab_results: dict[str, FormResult] = {}
        ac_results: dict[str, FormResult] = {}
        abc_results: dict[str, FormResult] = {}
        selection: dict[str, Any] | None = None
        if "D" in requested:
            d_results, selection = self.evaluate_d(a_results, b_results, c_results)
        if "AB" in requested:
            ab_results = self.compose_ab(a_results, b_results)
        if "AC" in requested:
            ac_results = self.compose_ac(a_results, c_results)
        if "ABC" in requested:
            abc_results = self.compose_abc(b_results, c_results)
        variants_block: dict[str, Any] = {}
        for name, results in (("A", a_results), ("B", b_results),
                              ("C", c_results), ("D", d_results),
                              ("AB", ab_results), ("AC", ac_results),
                              ("ABC", abc_results)):
            if name not in requested:
                continue
            ordered = [results[entry.form_id] for entry in self.registry.entries]
            if name in PROXY_ONLY_VARIANTS:
                aggregate = aggregate_proxy(ordered)
            else:
                aggregate = self.aggregate(ordered)
                if name in ("AC", "ABC"):
                    aggregate["proxy"] = aggregate_proxy(ordered)
            variants_block[name] = {
                "status": ("RUN" if any(result.status == "RUN" for result in ordered)
                           else "NOT_RUN"),
                "composition": dict(COMPOSITION[name]),
                "aggregate": aggregate,
                "forms": [result.public() for result in ordered],
            }
        return {
            "variants": variants_block,
            "selection": selection,
            "runIndex": self.run_index.public(),
        }
