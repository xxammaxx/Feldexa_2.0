# T403 Wohngeld-Qualifikation

- **Verdikt**: `FAIL`
- **Evidenzklasse**: `EMULATOR`
- **Seiten**: 8
- **Vorschläge**: 286 (259 mit Label, 286 mit OCR)
- **Label-Coverage**: 90.6 %
- **Label-Genauigkeit**: 36.7 % (95 gematcht, 164 abweichend, 0 ohne Quelle)
- **Typen**: text 78, checkbox 154, multiline 39, date 8, number 6, signature 1
- **Starke Typ-Erwartungen**: 67, Abweichungen 10 (14.9 %)
- **Checkboxen**: GT 153, TP 114, FN 39, FP 40; Recall 74.5 %, Precision 74.0 %
- **ML-Kit-Kontrolle**: 70 Zeilen, CER 18.4 % (S 1, D 231, I 245)
- **Export**: nicht verifiziert, 0 Seiten, gefüllte Typen: 

## Befunde

- label accuracy 0.367 below 0.9
- type mismatch rate 0.149 above 0.05
- checkbox recall 0.745 below 0.95
- checkbox precision 0.740 below 0.95
- OCR control CER 0.184 above 0.12
- export verification did not pass
- export page count 0, expected 8
- export artifact sha256 missing or malformed
- mandatory filled type text is missing
- mandatory filled type date is missing
