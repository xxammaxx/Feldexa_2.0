import sys, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from recognition_optimizer.geometry.cli import classify_predictions


def field(fid, x, y, w, h):
    return {"id": fid, "pageIndex": 0, "type": "text",
            "rect": {"xPt": x, "yPt": y, "widthPt": w, "heightPt": h}}


def suggestion(sid, x, y, w, h):
    return {"id": sid, "pageIndex": 0, "rect": {"x": x, "y": y, "width": w, "height": h}}


class PredictionClassificationTest(unittest.TestCase):
    def test_directions_are_separated(self):
        fields = [field("a", 0, 0, 100, 20), field("b", 0, 50, 100, 20)]
        predictions = {"suggestions": [
            suggestion("p_merge", 0, 0, 100, 70),
            suggestion("p_inset", 25, 5, 50, 10),
            suggestion("p_line", 0, 100, 300, 2),
            suggestion("p_square", 200, 200, 6, 6),
        ]}
        findings = [
            {"kind": "unmatched_gt", "gtId": "a", "primaryClass": "field_geometry", "gtCause": "table_cell_caption_band"},
            {"kind": "unmatched_prediction", "predictionId": "p_merge", "primaryClass": "field_geometry"},
            {"kind": "unmatched_prediction", "predictionId": "p_inset", "primaryClass": "field_geometry"},
            {"kind": "unmatched_prediction", "predictionId": "p_line", "primaryClass": "field_geometry"},
            {"kind": "unmatched_prediction", "predictionId": "p_square", "primaryClass": "field_geometry"},
        ]
        result = classify_predictions(findings, predictions, fields)
        rows = {row["id"]: row["cause"] for row in result["rows"]}
        self.assertEqual(rows["a"], "table_cell_caption_band")
        self.assertEqual(rows["p_merge"], "merged_component")
        self.assertEqual(rows["p_inset"], "box_inset_smaller_than_field")
        self.assertEqual(rows["p_line"], "spurious_line_fragment")
        self.assertEqual(rows["p_square"], "spurious_glyph_like_square")

    def test_nested_content_suggestions_are_accepted(self):
        fields = [field("a", 0, 0, 100, 20)]
        predictions = {"content": {"suggestions": [suggestion("p_inset", 25, 5, 50, 10)]}}
        findings = [{"kind": "unmatched_prediction", "predictionId": "p_inset", "primaryClass": "field_geometry"}]
        result = classify_predictions(findings, predictions, fields)
        self.assertEqual(result["rows"][0]["cause"], "box_inset_smaller_than_field")

    def test_non_geometry_findings_are_ignored(self):
        result = classify_predictions(
            [{"kind": "unmatched_gt", "gtId": "a", "primaryClass": "wrong_label"}],
            {"suggestions": []},
            [field("a", 0, 0, 10, 10)],
        )
        self.assertEqual(result["rows"], [])


if __name__ == "__main__":
    unittest.main()
