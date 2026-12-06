# T403 non-checkbox label error distribution (2026-12-06, lab diagnostic)

Input: run `run-20261205-textmissing-product`, v3 reference, official one-to-one
IoU matching. The table below uses the lab `canonical_text` comparator and is a
**diagnostic**, not the official metric. The official v3 result for the same
pairs is 58/115 = 50.43 %; the canonical comparator reports 67/115.

| Type | Matched | Correct | Main error |
|---|---:|---:|---|
| text | 72 | 45 | sibling/stacked header, prose |
| number | 21 | 6 | 11 wrong caption, 3 missing |
| multiline | 12 | 9 | 3 wrong caption |
| date | 7 | 4 | 3 wrong caption |
| signature | 3 | 3 | none |

Cause split (115 matched):

| Cause | Count |
|---|---:|
| correct (canonical) | 67 |
| other wrong caption (sibling/stacked/value) | 36 |
| valid context label (not primary) | 5 |
| paragraph or instruction | 4 |
| missing label | 3 |

## Dominant general cause: stacked/sibling caption ownership

The largest bucket is not missing OCR or type confusion. It is **choosing a
neighbour's caption**. Examples:

- `Familienstand` cell labelled `Geschlecht` (stacked header);
- `Geburtsdatum` cell labelled `Geburtsort` (stacked header);
- `Familienstand` cells labelled `divers` (the option word below);
- `Name, Vorname, ggf. Geburtsname` labelled with the row above's caption.

This is a general ownership problem in stacked table headers and option rows,
not a form-specific vocabulary issue. The existing caption-block/column rules
prevent many cases but not all. The next product candidate is a stricter
cell-owned stacked-header rule: a field may own the header line whose column band
and row band contain the field's top edge, and must not inherit a sibling's
anchor line.

Secondary buckets: 4 prose/instruction labels (large text above/below), 3 numbers
without a label, 5 labels that are valid context but not the primary caption.

## Why this matters

If the 36 sibling/stacked errors were fixed, the canonical diagnostic would rise
from 58.3 % to roughly 89.6 % before any OCR or detection change. This is the
largest single non-checkbox quality lever and is independent of the recall
reconstruction.


## Refined reclassification of the wrong labels (correction)

The canonical diagnostic has 67 correct and **48 wrong** labels out of 115
matched non-checkbox fields. A second pass compared each product label with the
GT primary, its containment, nearby reference fields and table fragments. The 48
are not one error class:

| Class | Count | Meaning |
|---|---:|---|
| Partial/combined header | 5 | Product label is a valid line or extension of the GT primary (e.g. `Name, Vorname, ggf. Geburtsname` vs `Name, Vorname,`). GT convention. |
| Sibling field label | 7 | Product label equals a different reference field's label nearby (3 `divers`, 2 `nein`, `Grund für die Änderung`, `Für wen? ...`). |
| Page-4 table fragment | 5 | `(Name, Vorname)` or `Haushaltsmitglied` captured as the label instead of the column/row header. |
| Unrelated | 27 | Mostly page-4 row labels/column fragments; needs table-role reconstruction. |
| Other/instruction | 4 | Empty or non-comparable labels, including `p07-mult-002` (an instruction fragment re-bucketed from the script's `partial` class). |

Page 4 accounts for 24 of the 48 (16 unrelated + 5 table fragments + 3 other).

The earlier statement that fixing the wrong labels would reach ~89.6 % was too
optimistic. The clear near-term ownership target is **7 sibling cases**. Fixing
them raises the canonical diagnostic from 67/115 to about 74/115 = 64.3 %. The
page-4 table cluster (24/48) is a separate table-role/header problem, not a
sibling-caption bug. Evidence scripts and JSON are under
`reports/t403/lab-fex-de-textmissing/` (`wrong_label_pairs.json`,
`wrong_roles.txt`); only aggregate counts are committed.
