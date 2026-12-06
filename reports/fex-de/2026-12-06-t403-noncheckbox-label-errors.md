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
