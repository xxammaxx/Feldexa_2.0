import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from recognition_optimizer.assignment.blocks import build_blocks
from recognition_optimizer.assignment.cost import (
    ColumnHeaderConfig,
    CostWeights,
    column_header_fields,
    page_pair_costs,
)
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


def field(identifier, x, y, width, height, field_type="text"):
    return GtField(
        id=identifier,
        page_index=0,
        box=Box(x, y, width, height),
        field_type=field_type,
        label=None,
        label_required=True,
    )


class BlockGroupingTest(unittest.TestCase):
    def test_wrapped_caption_is_one_block(self):
        lines = [
            observation("u", "Anschrift", 100, 270, 70, 10),
            observation("l", "(Straße, Hausnr., PLZ, Ort)", 100, 283, 140, 10),
        ]
        blocks = build_blocks(lines)
        self.assertEqual(len(blocks), 1)
        self.assertEqual(blocks[0].text, "Anschrift\n(Straße, Hausnr., PLZ, Ort)")
        self.assertEqual([line.id for line in blocks[0].lines], ["u", "l"])
        self.assertEqual(blocks[0].id, "l")

    def test_stacked_option_words_are_not_merged(self):
        lines = [
            observation("a", "weiblich", 100, 300, 40, 8),
            observation("b", "divers", 100, 309, 30, 8),
        ]
        blocks = build_blocks(lines)
        self.assertEqual(len(blocks), 2)
        self.assertEqual({block.text for block in blocks}, {"weiblich", "divers"})

    def test_three_line_column_header_is_one_block(self):
        lines = [
            observation("a", "Verhältnis zur", 400, 67, 50, 8),
            observation("b", "antragstellen\u00ad", 400, 76, 45, 8),
            observation("c", "den Person", 404, 86, 42, 8),
        ]
        blocks = build_blocks(lines)
        self.assertEqual(len(blocks), 1)
        self.assertEqual(blocks[0].text, "Verhältnis zur\nantragstellenden Person")
        self.assertEqual(len(blocks[0].lines), 3)

    def test_block_order_is_permutation_invariant(self):
        lines = [
            observation("a", "Name, Vorname,", 60, 60, 100, 8),
            observation("b", "ggf. Geburtsname", 60, 69, 100, 8),
            observation("c", "Geburtsdatum,", 180, 60, 60, 8),
            observation("d", "Geburtsort", 180, 69, 60, 8),
        ]
        first = build_blocks(lines)
        second = build_blocks(list(reversed(lines)))
        self.assertEqual([block.text for block in first], [block.text for block in second])
        self.assertEqual([block.id for block in first], [block.id for block in second])


class ColumnHeaderTest(unittest.TestCase):
    def _table(self):
        header = observation("h", "Geburtsdatum,", 100, 260, 70, 10)
        header2 = observation("h2", "Geburtsort", 100, 274, 70, 10)
        fields = [
            field("a", 100, 300, 80, 20),
            field("b", 100, 350, 80, 20),
            field("c", 100, 400, 80, 20),
        ]
        return fields, [header, header2]

    def test_header_labels_the_whole_column(self):
        fields, lines = self._table()
        blocks = build_blocks(lines)
        columns = column_header_fields(blocks, fields, ColumnHeaderConfig())
        self.assertEqual(len(columns), 1)
        self.assertEqual(columns[blocks[0].id], ["a", "b", "c"])

    def test_far_header_heads_no_column(self):
        fields = [field("a", 100, 500, 80, 20), field("b", 100, 550, 80, 20)]
        lines = [observation("h", "Persönliche Angaben", 100, 120, 80, 10)]
        blocks = build_blocks(lines)
        self.assertEqual(column_header_fields(blocks, fields, ColumnHeaderConfig()), {})

    def test_intervening_label_ends_the_column(self):
        fields = [
            field("a", 100, 300, 80, 20),
            field("b", 100, 340, 80, 20),
            field("c", 100, 420, 80, 20),
        ]
        lines = [
            observation("h", "Geburtsdatum", 100, 260, 70, 10),
            observation("own", "Anschrift", 100, 405, 80, 10),
        ]
        blocks = build_blocks(lines)
        columns = column_header_fields(blocks, fields, ColumnHeaderConfig())
        header_block = next(block for block in blocks if block.text == "Geburtsdatum")
        self.assertEqual(columns.get(header_block.id), ["a", "b"])


class RowOptionCostTest(unittest.TestCase):
    def test_row_caption_penalises_a_short_line_above(self):
        target = field("f", 100, 300, 60, 24)
        above = observation("ja", "ja", 100, 288, 10, 8)
        beside = observation("euro", "Euro", 165, 305, 25, 8)
        weights = CostWeights()
        fields = [target]
        lines = [above, beside]
        costs, _stats = page_pair_costs(lines, fields, None, weights)
        above_cost = costs[("f", "ja")].cost
        beside_cost = costs[("f", "euro")].cost
        self.assertLess(beside_cost, above_cost)


if __name__ == "__main__":
    unittest.main()
