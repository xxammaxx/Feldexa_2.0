import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from recognition_optimizer.assignment.model import TextObservation
from recognition_optimizer.assignment.blocks import TextBlock
from recognition_optimizer.repair.multiline_labels import (
    RepairConfig,
    RepairField,
    apply_repairs,
    repair_multiline_labels,
)
from recognition_optimizer.schema import Box


def observation(identifier, text, x, y, width, height, page=0):
    return TextObservation(
        id=identifier,
        page_index=page,
        index=0,
        text=text,
        box=Box(x, y, width, height),
        confidence=1.0,
    )


def block(identifier, text, x, y, width, height, page=0):
    line = observation(identifier + "-line", text, x, y, width, height, page)
    return TextBlock(
        id=identifier,
        page_index=page,
        index=0,
        text=text,
        box=Box(x, y, width, height),
        confidence=1.0,
        source="test",
        lines=(line,),
    )


def field(identifier, text, x, y, width, height, field_type="multiline", page=0):
    return RepairField(
        id=identifier,
        page_index=page,
        box=Box(x, y, width, height),
        field_type=field_type,
        label=text,
    )


def repair(one_field, blocks, width=595.32):
    return repair_multiline_labels(
        [one_field], {0: blocks}, {0: width}, RepairConfig()
    )


class LocalCaptionTest(unittest.TestCase):
    def test_local_above_caption_replaces_side_row_label(self):
        target = field("f", "nein", 100, 200, 80, 30)
        blocks = [
            block("option", "nein", 40, 205, 20, 8),
            block("caption", "Derzeit ausgeuebte Taetigkeit", 100, 193, 100, 8),
        ]
        repairs = repair(target, blocks)
        self.assertEqual(len(repairs), 1)
        self.assertEqual(repairs[0].reason, "local_above_caption")
        self.assertEqual(repairs[0].new_label, "Derzeit ausgeuebte Taetigkeit")

    def test_short_above_caption_beats_far_column_header(self):
        target = field("f", "nein", 100, 200, 80, 30)
        blocks = [
            block("local", "Kurzer Hinweis", 100, 193, 80, 8),
            block("header", "Name, Vorname, ggf. Geburtsname", 100, 60, 120, 20),
        ]
        repairs = repair(target, blocks)
        self.assertEqual(repairs[0].reason, "local_above_caption")
        self.assertEqual(repairs[0].new_label, "Kurzer Hinweis")

    def test_inline_caption_wins_for_tall_field_over_section_heading(self):
        target = field("f", "Aenderungen oder Ergaenzungen unter Nummer(n)",
                       100, 500, 200, 60)
        blocks = [
            block("section", "Aenderungen oder Ergaenzungen unter Nummer(n)",
                  100, 480, 180, 10),
            block("inline", "Ort, Datum", 100, 505, 60, 8),
        ]
        repairs = repair(target, blocks)
        self.assertEqual(len(repairs), 1)
        self.assertEqual(repairs[0].reason, "inline_caption")
        self.assertEqual(repairs[0].new_label, "Ort, Datum")


class ColumnHeaderTest(unittest.TestCase):
    def test_column_header_above_replaces_below_row_heading(self):
        target = field("f", "erhoehen oder verringern?", 100, 200, 100, 40)
        blocks = [
            block("below", "Wird sich die Zahl auf Dauer erhoehen oder verringern?",
                  60, 280, 300, 20),
            block("header", "Name, Vorname, ggf. Geburtsname", 100, 60, 120, 20),
        ]
        repairs = repair(target, blocks)
        self.assertEqual(len(repairs), 1)
        self.assertEqual(repairs[0].reason, "column_header")
        self.assertEqual(repairs[0].new_label, "Name, Vorname, ggf. Geburtsname")

    def test_column_header_not_used_when_current_label_is_a_left_row_label(self):
        target = field("f", "(Name, Vorname)", 155, 250, 134, 28)
        blocks = [
            block("left", "Antragsteller(in)\n(Name, Vorname)", 62, 253, 64, 17),
            block("header", "Art der Einnahmen, z. B.", 160, 120, 92, 9),
        ]
        repairs = repair(target, blocks)
        self.assertEqual(repairs, [])

    def test_unit_annotation_replaces_garbled_long_label(self):
        target = field("f", "rpositiven Ein- (erhoehte Werbungskosten", 300, 200, 80, 30)
        blocks = [
            block("unit", "- in Euro -", 300, 180, 40, 8),
            block("footnote", "erhoehte Werbungskosten und Kinderbetreuungskosten", 300, 100, 80, 40),
        ]
        repairs = repair(target, blocks)
        self.assertEqual(len(repairs), 1)
        self.assertEqual(repairs[0].reason, "unit_annotation")
        self.assertEqual(repairs[0].new_label, "- in Euro -")


class ConservativeTest(unittest.TestCase):
    def test_supported_label_is_kept(self):
        target = field("f", "Name, Vorname, Anschrift", 100, 200, 120, 30)
        blocks = [block("caption", "Name, Vorname, Anschrift", 100, 190, 120, 8)]
        self.assertEqual(repair(target, blocks), [])

    def test_list_block_is_not_a_caption(self):
        target = field("f", "Sachleistungen", 155, 279, 134, 28)
        blocks = [
            block("list", "- Gehalt/Lohn\n- Renten, Pensionen\n- Sachleistungen",
                  160, 130, 120, 120),
        ]
        self.assertEqual(repair(target, blocks), [])

    def test_prose_section_heading_is_not_promoted(self):
        target = field("f", "Die Fragen, die Hinweise und die Erklaerung habe ich verstanden.",
                       100, 500, 200, 60)
        blocks = [block("prose", "Die Fragen, die Hinweise und die Erklaerung habe ich verstanden.",
                        100, 480, 200, 10)]
        self.assertEqual(repair(target, blocks), [])

    def test_group_heading_is_not_a_caption(self):
        target = field("f", "nein", 100, 200, 80, 30)
        blocks = [block("group", "Ganze Gruppe", 0, 190, 500, 8)]
        self.assertEqual(repair(target, blocks), [])

    def test_non_multiline_fields_are_not_repaired(self):
        target = field("f", "nein", 100, 200, 80, 30, field_type="text")
        blocks = [block("caption", "Derzeit ausgeuebte Taetigkeit", 100, 193, 100, 8)]
        self.assertEqual(repair(target, blocks), [])

    def test_repair_is_idempotent(self):
        target = field("f", "nein", 100, 200, 80, 30)
        blocks = [block("caption", "Derzeit ausgeuebte Taetigkeit", 100, 193, 100, 8)]
        first = repair(target, blocks)
        self.assertEqual(len(first), 1)
        repaired = field("f", first[0].new_label, 100, 200, 80, 30)
        self.assertEqual(repair(repaired, blocks), [])

    def test_apply_repairs_only_changes_target_labels(self):
        run = {
            "content": {
                "suggestions": [
                    {"id": "a", "labelText": "alt", "rect": {}},
                    {"id": "b", "labelText": "bleibt", "rect": {}},
                ]
            }
        }
        target = field("a", "alt", 100, 200, 80, 30)
        repairs = repair(target, [block("caption", "neu", 100, 190, 80, 8)])
        applied = apply_repairs(run, repairs)
        labels = {item["id"]: item["labelText"] for item in applied["content"]["suggestions"]}
        self.assertEqual(labels, {"a": "neu", "b": "bleibt"})
        self.assertEqual(run["content"]["suggestions"][0]["labelText"], "alt")


class LeakageTest(unittest.TestCase):
    def test_repair_module_contains_no_form_specific_evidence(self):
        source = Path(__file__).resolve().parents[1] / "recognition_optimizer" / "repair" / "multiline_labels.py"
        text = source.read_text(encoding="utf-8").lower()
        for forbidden in ("reference.json", "ground_truth", "s_p0_", "s_p1_", "wohngeld"):
            self.assertNotIn(forbidden, text)
