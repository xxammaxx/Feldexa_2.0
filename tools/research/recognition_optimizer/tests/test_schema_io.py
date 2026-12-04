import json, tempfile, unittest
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from recognition_optimizer.schema import Box, GtField, Suggestion, match_by_iou, normalize_label
from recognition_optimizer.io import load_run, load_corpus_gt, to_metrics_gt

class SchemaTest(unittest.TestCase):
    def test_iou_and_distance(self):
        a = Box(0, 0, 10, 10); b = Box(5, 0, 10, 10)
        self.assertAlmostEqual(a.iou(b), 50/150)
        self.assertAlmostEqual(a.center_distance(b), 5.0)
    def test_normalization_preserves_raw(self):
        self.assertEqual(normalize_label("Höhe der (Brutto-)"), "hoehe der brutto")
        self.assertEqual(normalize_label("Straße / Straße"), "strasse strasse")
    def test_iou_matching_is_deterministic(self):
        gt = [GtField("g", 0, Box(0,0,10,10), "text", "A", True)]
        preds = [Suggestion("p",0,Box(0,0,10,10),"text","A")]
        self.assertEqual(match_by_iou(gt, preds), [(0,0,1.0)])

class IoTest(unittest.TestCase):
    def test_roundtrip_synthetic(self):
        run = {"suiteId":"s","content":{"pages":[{"index":0,"geometry":{"cropBox":{"width":100,"height":200}}}],
               "suggestions":[{"id":"p","pageIndex":0,"rect":{"x":1,"y":2,"width":3,"height":4},"proposedType":"text","labelText":"A","confidence":0.5,"evidence":{}}]},
               "ocrControl":{"lines":[{"text":"A","rect":{"x":1,"y":2,"width":3,"height":4},"confidence":0.9}]}}
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"run.json"; p.write_text(json.dumps(run))
            doc=load_run(p)
            self.assertEqual(doc.pages[0].width,100)
            self.assertEqual(doc.suggestions[0].label_text,"A")
            self.assertEqual(doc.ocr_lines[0].text,"A")
    def test_corpus_gt_adapter(self):
        gt={"form":{"id":"f","family":"wohngeld","split":"validation","sha256":"a"*64},
            "pages":[{"index":0,"widthPt":100,"heightPt":200}],
            "fields":[{"id":"g","pageIndex":0,"rect":{"xPt":1,"yPt":2,"widthPt":3,"heightPt":4},"type":"radio","label":"X","labelRequired":True,"labelVerification":"text-confirmed","verification":"widget-rect+vector-confirmed"}]}
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"gt.json"; p.write_text(json.dumps(gt))
            doc=load_corpus_gt(p)
            self.assertEqual(doc.fields[0].field_type,"checkbox")
            out=to_metrics_gt(doc)
            self.assertEqual(out["fields"][0]["type"],"checkbox")

if __name__ == "__main__": unittest.main()
