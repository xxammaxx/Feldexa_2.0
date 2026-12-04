import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from recognition_optimizer.assignment.cost import CostWeights, pair_cost, relation_evidence
from recognition_optimizer.assignment.model import TextObservation
from recognition_optimizer.assignment.structure import PageStructure, Rule
from recognition_optimizer.assignment.text import (
    canonical_text,
    display_text,
    is_heading_like,
    is_value_like,
)
from recognition_optimizer.schema import Box, GtField


def observation(text, x, y, width, height, confidence=1.0, page=0, index=0):
    return TextObservation(
        id=f"l{index}",
        page_index=page,
        index=index,
        text=text,
        box=Box(x, y, width, height),
        confidence=confidence,
    )


def field(x, y, width, height, field_type="text", page=0):
    return GtField(
        id="f",
        page_index=page,
        box=Box(x, y, width, height),
        field_type=field_type,
        label=None,
        label_required=True,
    )


class TextCanonicalisationTest(unittest.TestCase):
    def test_umlauts_and_punctuation(self):
        self.assertEqual(canonical_text("Höhe der (Brutto-)"), "hoehe der brutto")

    def test_soft_hyphen_and_line_break_rejoin(self):
        self.assertEqual(canonical_text("Staatsange\u00ad\nhörigkeit"), "staatsangehoerigkeit")
        self.assertEqual(canonical_text("Ein-\nnahmen"), "einnahmen")

    def test_display_text_rejoins_hyphenated_spans(self):
        self.assertEqual(display_text(["Staatsange\u00ad", "hörigkeit"]), "Staatsangehörigkeit")
        self.assertEqual(display_text(["Verhältnis zur", "antragstellen\u00ad", "den Person"]),
                         "Verhältnis zur\nantragstellenden Person")

    def test_value_like(self):
        self.assertTrue(is_value_like("12.03.1980"))
        self.assertTrue(is_value_like("1.234,56"))
        self.assertTrue(is_value_like("TT.MM.JJJJ"))
        self.assertFalse(is_value_like("Geburtsdatum"))

    def test_heading_like(self):
        self.assertTrue(is_heading_like("Name, Vorname,"))
        self.assertFalse(is_heading_like("Haben Sie in den letzten zwölf Monaten bereits Wohngeld beantragt oder erhalten?"))


class RelationTest(unittest.TestCase):
    def test_option_text_is_right_of_checkbox(self):
        box = field(100, 300, 8, 8, "checkbox")
        line = observation("weiblich", 112, 300, 40, 9)
        evidence = relation_evidence(line, box)
        self.assertIsNotNone(evidence)
        self.assertEqual(evidence.relation, "right")
        self.assertAlmostEqual(evidence.gap, 4.0)

    def test_descender_may_touch_the_widget_top(self):
        box = field(100, 300, 200, 24)
        line = observation("Anschrift der Person", 102, 291, 120, 10)
        evidence = relation_evidence(line, box)
        self.assertIsNotNone(evidence)
        self.assertEqual(evidence.relation, "above")

    def test_ruled_column_header_is_recognised(self):
        rules = [
            Rule("h", 100, 90, 300), Rule("h", 120, 90, 300), Rule("h", 140, 90, 300),
            Rule("v", 90, 100, 140), Rule("v", 300, 100, 140),
        ]
        structure = PageStructure(rules)
        box = field(95, 124, 200, 12)
        line = observation("Geburtsdatum", 95, 104, 200, 10)
        evidence = relation_evidence(line, box, structure)
        self.assertIsNotNone(evidence)
        self.assertTrue(evidence.column_header)

    def test_value_like_line_costs_more(self):
        weights = CostWeights()
        box = field(100, 300, 200, 24)
        label = observation("Name", 102, 291, 50, 10)
        value = observation("12.03.1980", 102, 291, 60, 10)
        label_evidence = relation_evidence(label, box)
        value_evidence = relation_evidence(value, box)
        label_cost, _ = pair_cost(label, box, label_evidence, weights)
        value_cost, _ = pair_cost(value, box, value_evidence, weights)
        self.assertLess(label_cost, value_cost)


if __name__ == "__main__":
    unittest.main()
