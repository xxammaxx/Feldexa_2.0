import json
import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from recognition_optimizer.assignment.export import (
    assignment_output,
    validate_output,
)
from recognition_optimizer.assignment.global_solver import solve_document
from recognition_optimizer.assignment.model import TextObservation
from recognition_optimizer.schema import Box, GtField

SHA = "a" * 64


def observation(identifier, text, x, y, width, height):
    return TextObservation(
        id=identifier,
        page_index=0,
        index=0,
        text=text,
        box=Box(x, y, width, height),
        confidence=1.0,
    )


def field(identifier, x, y, width, height, field_type="text"):
    return GtField(
        id=identifier,
        page_index=0,
        box=Box(x, y, width, height),
        field_type=field_type,
        label=None,
        label_required=True,
    )


def solve(fields, lines):
    return solve_document("form", "test", fields, lines)


class ExportContractTest(unittest.TestCase):
    def _payload(self):
        fields = [
            field("s_1", 100, 300, 100, 20),
            field("s_2", 100, 360, 100, 20),
            field("s_3", 100, 480, 100, 20),
        ]
        lines = [
            observation("l1", "Anschrift", 100, 284, 80, 10),
            observation("l2", "Telefonnummer", 100, 344, 90, 10),
        ]
        return assignment_output(solve(fields, lines), form_id="demo", source_sha256=SHA)

    def test_schema_and_field_ids(self):
        payload = self._payload()
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["kind"], "rec-opt-assignment-output")
        self.assertEqual(payload["formId"], "demo")
        self.assertEqual(payload["sourceSha256"], SHA)
        self.assertEqual(payload["engine"]["name"], "recognition-optimizer-assignment")
        self.assertEqual(payload["engine"]["version"], "1")
        self.assertEqual(payload["textSource"], "test")
        self.assertEqual(
            [item["fieldId"] for item in payload["assignments"]],
            ["s_1", "s_2", "s_3"],
        )
        for item in payload["assignments"]:
            self.assertIsInstance(item["score"], float)
            self.assertTrue(item["assignmentId"].startswith(item["fieldId"]))
        self.assertEqual(len({item["assignmentId"] for item in payload["assignments"]}), 3)
        self.assertEqual(validate_output(payload, {"s_1", "s_2", "s_3"}), [])

    def test_unresolved_and_ambiguous_clear_the_label_claim(self):
        payload = self._payload()
        by_field = {item["fieldId"]: item for item in payload["assignments"]}
        self.assertIn(by_field["s_3"]["status"], ("unresolved", "ambiguous"))
        self.assertIsNone(by_field["s_3"]["labelText"])
        for item in payload["assignments"]:
            if item["status"] != "assigned":
                self.assertIsNone(item["labelText"])
            else:
                self.assertTrue(item["labelText"])
                self.assertIsNotNone(item["observationId"])

    def test_claims_never_reuse_one_ordinary_observation(self):
        payload = self._payload()
        owners: dict[str, list[str]] = {}
        for item in payload["assignments"]:
            if item["status"] == "assigned":
                owners.setdefault(item["observationId"], []).append(item["fieldId"])
        for observation_id, field_ids in owners.items():
            self.assertEqual(
                len(field_ids),
                1,
                f"{observation_id} claimed by {field_ids}",
            )

    def test_byte_identical_export(self):
        first = json.dumps(self._payload(), sort_keys=True, ensure_ascii=False)
        second = json.dumps(self._payload(), sort_keys=True, ensure_ascii=False)
        self.assertEqual(first, second)

    def test_unknown_field_id_is_rejected(self):
        payload = self._payload()
        payload["assignments"][0]["fieldId"] = "not_in_run"
        self.assertIn("unknownField:not_in_run", validate_output(payload, {"s_1"}))

    def test_ambiguous_status_clears_claim(self):
        fields = [field("s_1", 100, 300, 150, 24)]
        lines = [
            observation("a", "Anschrift", 102, 286.2, 80, 6),
            observation("b", "Anschrift der Person", 102, 287.0, 100, 6),
        ]
        result = solve(fields, lines)
        assignment = result.pages[0].assignments[0]
        self.assertEqual(assignment.status, "ambiguous")
        payload = assignment_output(result, form_id="demo", source_sha256=SHA)
        self.assertIsNone(payload["assignments"][0]["labelText"])

    def test_schema_rejects_string_engine_and_null_score(self):
        payload = self._payload()
        payload["engine"] = "recognition-optimizer-assignment/1"
        self.assertIn("engine", validate_output(payload, {"s_1", "s_2", "s_3"}))
        payload = self._payload()
        payload["assignments"][0]["score"] = None
        self.assertIn("score:s_1", validate_output(payload, {"s_1", "s_2", "s_3"}))

    def test_one_to_many_group_header_is_representable(self):
        fields = [
            field("c1", 100, 300, 8, 8, "checkbox"),
            field("c2", 160, 300, 8, 8, "checkbox"),
        ]
        lines = [observation("h", "Geschlecht", 100, 282, 80, 10)]
        result = solve(fields, lines)
        payload = assignment_output(result, form_id="demo", source_sha256=SHA)
        by_field = {item["fieldId"]: item for item in payload["assignments"]}
        self.assertEqual(by_field["c1"]["labelText"], "Geschlecht")
        self.assertEqual(by_field["c2"]["labelText"], "Geschlecht")
        self.assertEqual(by_field["c1"]["observationId"], "h")
        self.assertEqual(by_field["c2"]["observationId"], "h")
        self.assertNotEqual(by_field["c1"]["assignmentId"],
                            by_field["c2"]["assignmentId"])
        self.assertEqual(validate_output(payload, {"c1", "c2"}), [])


if __name__ == "__main__":
    unittest.main()
