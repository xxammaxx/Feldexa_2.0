import json
import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from recognition_optimizer.assignment.global_solver import SolverConfig, solve_document
from recognition_optimizer.assignment.model import TextObservation
from recognition_optimizer.schema import Box, GtField


def observation(identifier, text, x, y, width, height, page=0):
    return TextObservation(
        id=identifier,
        page_index=page,
        index=0,
        text=text,
        box=Box(x, y, width, height),
        confidence=1.0,
    )


def field(identifier, x, y, width, height, field_type="text", page=0):
    return GtField(
        id=identifier,
        page_index=page,
        box=Box(x, y, width, height),
        field_type=field_type,
        label=None,
        label_required=True,
    )


def solve(fields, lines, **kwargs):
    return solve_document("synthetic", "test", fields, lines, None, **kwargs)


def by_id(result):
    return {
        assignment.field_id: assignment
        for page in result.pages
        for assignment in page.assignments
    }


class OneToOneTest(unittest.TestCase):
    def test_competing_labels_resolve_to_one_to_one(self):
        fields = [field("a", 100, 300, 100, 20), field("b", 230, 300, 100, 20)]
        lines = [
            observation("l1", "Anschrift der Person", 140, 280, 120, 10),
            observation("l2", "Telefonnummer", 270, 280, 120, 10),
        ]
        assignments = by_id(solve(fields, lines))
        self.assertEqual(assignments["a"].label, "Anschrift der Person")
        self.assertEqual(assignments["b"].label, "Telefonnummer")
        used = [assignment.spans[0]["observationId"] for assignment in assignments.values()]
        self.assertEqual(sorted(used), ["l1", "l2"])
        self.assertEqual(assignments["a"].shared_with, [])
        self.assertEqual(assignments["b"].shared_with, [])

    def test_single_line_is_never_reused_for_two_ordinary_fields(self):
        long_text = (
            "Haben Sie in den letzten zwölf Monaten bereits Wohngeld beantragt oder erhalten?"
        )
        fields = [field("a", 100, 300, 120, 20), field("b", 100, 350, 120, 20)]
        lines = [observation("l1", long_text, 100, 265, 120, 10)]
        assignments = by_id(solve(fields, lines))
        used = [
            assignment.spans[0]["observationId"]
            for assignment in assignments.values()
            if assignment.label is not None
        ]
        self.assertEqual(used.count("l1"), 1)


class GroupHeaderTest(unittest.TestCase):
    def test_short_header_labels_all_fields_below(self):
        fields = [
            field("a", 100, 300, 80, 20),
            field("b", 200, 300, 80, 20),
            field("c", 300, 300, 80, 20),
        ]
        lines = [observation("h", "Persönliche Angaben", 100, 270, 300, 12)]
        assignments = by_id(solve(fields, lines))
        self.assertEqual({assignment.label for assignment in assignments.values()},
                         {"Persönliche Angaben"})
        for assignment in assignments.values():
            self.assertEqual(sorted(assignment.shared_with), sorted(
                set(assignments) - {assignment.field_id}
            ))
            self.assertIn(assignment.status, ("assigned", "ambiguous"))

    def test_far_unsupported_header_does_not_invent_labels(self):
        fields = [
            field("a", 100, 400, 120, 20),
            field("b", 100, 450, 120, 20),
        ]
        lines = [observation("h", "Persönliche Angaben", 100, 120, 120, 12)]
        assignments = by_id(solve(fields, lines))
        for assignment in assignments.values():
            self.assertIsNone(assignment.label)
            self.assertIn(assignment.status, ("unresolved", "ambiguous"))
            self.assertIsNotNone(assignment.margin)


class CaptionTest(unittest.TestCase):
    def test_two_line_caption_is_merged(self):
        fields = [field("a", 100, 300, 150, 20)]
        lines = [
            observation("u", "Anschrift", 100, 270, 70, 10),
            observation("l", "(Straße, Hausnr., PLZ, Ort)", 100, 283, 140, 10),
        ]
        assignment = by_id(solve(fields, lines))["a"]
        self.assertEqual(assignment.label, "Anschrift\n(Straße, Hausnr., PLZ, Ort)")
        self.assertEqual(len(assignment.spans), 2)
        self.assertEqual(assignment.spans[1]["observationId"], "l")

    def test_completed_sentence_is_not_merged_into_the_caption(self):
        fields = [field("a", 100, 300, 150, 20)]
        lines = [
            observation("q", "Haben Sie bereits Wohngeld beantragt?", 100, 270, 150, 10),
            observation("l", "Anschrift", 100, 283, 70, 10),
        ]
        assignment = by_id(solve(fields, lines))["a"]
        self.assertEqual(assignment.label, "Anschrift")


class CheckboxTest(unittest.TestCase):
    def _group(self, with_options=True):
        fields = [
            field("c1", 100, 300, 8, 8, "checkbox"),
            field("c2", 160, 300, 8, 8, "checkbox"),
        ]
        lines = [observation("h", "Geschlecht", 100, 282, 80, 10)]
        if with_options:
            lines += [
                observation("o1", "weiblich", 112, 300, 40, 9),
                observation("o2", "männlich", 172, 300, 40, 9),
            ]
        return fields, lines

    def test_option_text_wins_over_group_header(self):
        fields, lines = self._group(with_options=True)
        assignments = by_id(solve(fields, lines))
        self.assertEqual(assignments["c1"].label, "weiblich")
        self.assertEqual(assignments["c2"].label, "männlich")
        for assignment in assignments.values():
            self.assertNotIn("Geschlecht", assignment.label or "")

    def test_group_header_is_the_fallback_without_options(self):
        fields, lines = self._group(with_options=False)
        assignments = by_id(solve(fields, lines))
        self.assertEqual(assignments["c1"].label, "Geschlecht")
        self.assertEqual(assignments["c2"].label, "Geschlecht")
        self.assertEqual(assignments["c1"].shared_with, ["c2"])


class AmbiguityTest(unittest.TestCase):
    def test_near_equal_candidates_are_ambiguous(self):
        fields = [field("a", 100, 300, 150, 24)]
        lines = [
            observation("l1", "Anschrift", 102, 286.2, 80, 6),
            observation("l2", "Anschrift der Person", 102, 287.0, 100, 6),
        ]
        assignment = by_id(solve(fields, lines))["a"]
        self.assertEqual(assignment.status, "ambiguous")
        self.assertIsNotNone(assignment.label)
        self.assertIsNotNone(assignment.margin)
        self.assertLess(assignment.margin, 0.06)
        self.assertIsNotNone(assignment.runner_up)

    def test_no_evidence_stays_unresolved(self):
        fields = [field("a", 100, 300, 150, 24)]
        lines = [observation("l1", "Ganz weit weg", 400, 600, 100, 10)]
        assignment = by_id(solve(fields, lines))["a"]
        self.assertIsNone(assignment.label)
        self.assertEqual(assignment.status, "unresolved")


class DeterminismTest(unittest.TestCase):
    def _scene(self):
        fields = [
            field("a", 100, 300, 100, 20),
            field("b", 230, 300, 100, 20),
            field("c", 100, 360, 100, 20),
        ]
        lines = [
            observation("l1", "Anschrift", 140, 280, 120, 10),
            observation("l2", "Telefon", 270, 280, 120, 10),
            observation("l3", "Name", 100, 340, 80, 10),
        ]
        return fields, lines

    def test_permutation_invariance(self):
        fields, lines = self._scene()
        first = by_id(solve(fields, lines))
        second = by_id(solve(list(reversed(fields)), list(reversed(lines))))
        self.assertEqual(first.keys(), second.keys())
        for key in first:
            self.assertEqual(first[key].label, second[key].label)
            self.assertEqual(first[key].status, second[key].status)
            self.assertEqual(first[key].canonical_label, second[key].canonical_label)

    def test_byte_identical_result(self):
        fields, lines = self._scene()
        first = json.dumps(solve(fields, lines).as_dict(), sort_keys=True)
        second = json.dumps(solve(fields, lines).as_dict(), sort_keys=True)
        self.assertEqual(first, second)


if __name__ == "__main__":
    unittest.main()
