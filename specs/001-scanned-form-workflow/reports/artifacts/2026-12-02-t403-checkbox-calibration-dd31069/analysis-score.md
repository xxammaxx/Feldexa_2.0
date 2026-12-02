# T403 Wohngeld-Qualifikation

- **Verdikt**: `FAIL`
- **Evidenzklasse**: `EMULATOR`
- **Seiten**: 8
- **Vorschläge**: 298 (261 mit Label, 298 mit OCR)
- **Label-Coverage**: 87.6 %
- **Label-Genauigkeit**: 42.9 % (112 gematcht, 149 abweichend, 0 ohne Quelle)
- **Typen**: text 79, checkbox 163, multiline 39, date 8, number 6, signature 3
- **Starke Typ-Erwartungen**: 103, Abweichungen 14 (13.6 %)
- **Checkboxen**: GT 153, TP 125, FN 28, FP 38; Recall 81.7 %, Precision 76.7 %
- **ML-Kit-Kontrolle**: 70 Zeilen, CER 18.4 % (S 1, D 231, I 245)
- **Export**: nicht verifiziert, 0 Seiten, gefüllte Typen: 

## Befunde

- label accuracy 0.429 below 0.9
- type mismatch rate 0.136 above 0.05
- checkbox recall 0.817 below 0.95
- checkbox precision 0.767 below 0.95
- OCR control CER 0.184 above 0.12
- export verification did not pass
- export page count 0, expected 8
- export artifact sha256 missing or malformed
- mandatory filled type text is missing
- mandatory filled type date is missing
