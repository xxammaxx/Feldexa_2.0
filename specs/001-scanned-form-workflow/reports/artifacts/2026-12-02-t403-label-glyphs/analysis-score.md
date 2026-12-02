# T403 Wohngeld-Qualifikation

- **Verdikt**: `FAIL`
- **Evidenzklasse**: `EMULATOR`
- **Seiten**: 8
- **Vorschläge**: 288 (261 mit Label, 288 mit OCR)
- **Label-Coverage**: 90.6 %
- **Label-Genauigkeit**: 42.9 % (112 gematcht, 149 abweichend, 0 ohne Quelle)
- **Typen**: text 78, checkbox 154, multiline 39, date 8, number 6, signature 3
- **Starke Typ-Erwartungen**: 101, Abweichungen 12 (11.9 %)
- **Checkboxen**: GT 153, TP 114, FN 39, FP 40; Recall 74.5 %, Precision 74.0 %
- **ML-Kit-Kontrolle**: 70 Zeilen, CER 18.4 % (S 1, D 231, I 245)
- **Export**: nicht verifiziert, 0 Seiten, gefüllte Typen: 

## Befunde

- label accuracy 0.429 below 0.9
- type mismatch rate 0.119 above 0.05
- checkbox recall 0.745 below 0.95
- checkbox precision 0.740 below 0.95
- OCR control CER 0.184 above 0.12
- export verification did not pass
- export page count 0, expected 8
- export artifact sha256 missing or malformed
- mandatory filled type text is missing
- mandatory filled type date is missing
