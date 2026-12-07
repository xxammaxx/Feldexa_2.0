# Cross-form evaluator validation (official field_metrics output)

| Status | `PASS` |
|---|---|
| Checked per-form files | 38 |
| Checked summary forms / families | 38 / 5 |
| Checked integer values | 1784 |
| Mismatches | 0 |

## Mismatches

| Form | Path | Evaluation | Reference |
|---|---|---:|---:|

## Presentation-only differences

| Kind | Count | Note |
|---|---:|---|
| noteFields | 38 | reference carries a corpus conversion note; the evaluator states its metric definition once at top level. |
| rateValuePrecision | 313 | reference keeps full float precision; the frozen baseline stores six decimals. Exact fractions are compared. |
| suiteIdConvention | 38 | reference per-form files use suiteId fex-de-corpus-gt-<id>; the evaluator uses form ids. |
