import sys, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from recognition_optimizer.geometry.evaluate import evaluate, match_candidates
from recognition_optimizer.geometry.raster import DetectedField


def cand(page, x, y, w, h, kind="text", surface="table_cell"):
    return DetectedField(page_index=page, x=x, y=y, w=w, h=h, kind=kind, surface=surface)


def field(fid, page, kind, x, y, w, h):
    return {"id": fid, "pageIndex": page, "type": kind,
            "rect": {"xPt": x, "yPt": y, "widthPt": w, "heightPt": h}}


class EvaluateTest(unittest.TestCase):
    def test_strict_one_to_one(self):
        fields = [field("a", 0, "text", 10, 10, 100, 20)]
        candidates = [cand(0, 10, 10, 100, 20), cand(0, 10, 10, 100, 20)]
        matches = match_candidates(candidates, fields, "strict")
        self.assertEqual(len(matches), 1)  # a second candidate cannot claim the same field
        metrics = evaluate(candidates, fields, "strict")
        self.assertEqual(metrics.true_positive, 1)
        self.assertEqual(metrics.precision, 0.5)
        self.assertEqual(metrics.recall, 1.0)

    def test_kind_compatibility(self):
        fields = [field("a", 0, "checkbox", 10, 10, 10, 10)]
        metrics = evaluate([cand(0, 10, 10, 10, 10, kind="text")], fields, "strict")
        self.assertEqual(metrics.true_positive, 0)

    def test_page_isolation(self):
        fields = [field("a", 1, "text", 10, 10, 100, 20)]
        metrics = evaluate([cand(0, 10, 10, 100, 20)], fields, "strict")
        self.assertEqual(metrics.true_positive, 0)

    def test_envelope_accepts_contained_smaller_candidate(self):
        fields = [field("a", 0, "text", 10, 10, 100, 40)]
        candidate = cand(0, 25, 20, 50, 20)
        self.assertEqual(evaluate([candidate], fields, "strict").true_positive, 0)
        self.assertEqual(evaluate([candidate], fields, "envelope").true_positive, 1)

    def test_envelope_rejects_candidate_larger_than_three_times(self):
        fields = [field("a", 0, "text", 10, 10, 20, 10)]
        candidate = cand(0, 0, 0, 90, 50)
        self.assertEqual(evaluate([candidate], fields, "envelope").true_positive, 0)

    def test_empty_sets(self):
        metrics = evaluate([], [], "strict")
        self.assertEqual((metrics.precision, metrics.recall, metrics.f1), (0.0, 0.0, 0.0))


if __name__ == "__main__":
    unittest.main()
