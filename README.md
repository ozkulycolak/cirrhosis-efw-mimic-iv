# Electrolyte-free water from IV medication carriers in critically ill adults with cirrhosis (MIMIC-IV v3.1)

Code and protocol for the descriptive cohort study:

> Çolak ÖY, Kılıç Ö. Electrolyte-free water equivalents from intravenous medication carriers in critically ill adults with cirrhosis: a prescription-linked descriptive cohort study in MIMIC-IV. (Manuscript submitted.)

The study measures how much electrolyte-free water (EFW140) and sodium aqueous intravenous medication carriers deliver in the first ICU day, inferring carrier composition from linked prescription records and carrying unresolved composition as scenario bounds.

## Contents

| Path | What it is |
| --- | --- |
| `protocol/siroz_protokol_v1_0.pdf` | Study protocol, version 1.0 (Turkish), locked 3 December 2026 before the final analysis. Not publicly registered. |
| `dictionary/composition_dictionary_v1.0.csv` | Carrier composition dictionary (Table S1 of the paper). The same rules are coded in the SQL. |
| `sql/siroz_analiz_v1_0.sql` | Locked primary analysis: cohort, carrier volumes, prescription linkage, composition, EFW140 and sodium/chloride loads, scenario bounds, patient-level Poisson bootstrap, sensitivity analyses. |
| `sql/siroz_hakem6_ek_denetim.sql` | Post hoc audit requested at peer review (Tables S4 to S8): patients with and without input records, candidate counts, drug keys, eMAR support, year-band agreement, dispersion. Steps 1 to 6 reproduce the locked script unchanged. |
| `sql/siroz_hakem7_kapsam_denetimi.sql` | Second post hoc audit: database-wide ICU event-table coverage by year band and unit, ingredient-event water check, multi-preparation drug-key sensitivity, additive lines, base products (Tables 3, S1, S4, S6). Steps 1 to 6 reproduce the locked script unchanged. |
| `SHA256SUMS.txt` | SHA-256 hashes of the files above. |

SQL comments and column labels are in Turkish.

## Requirements

- Credentialed PhysioNet access to MIMIC-IV v3.1 (https://doi.org/10.13026/kpb9-mt58) and its Google BigQuery copy (`physionet-data.mimiciv_3_1_hosp`, `physionet-data.mimiciv_3_1_icu`).
- A Google Cloud project for BigQuery billing.

No MIMIC-IV data are included in this repository.

## How to run

1. Open the BigQuery console in a project linked to your PhysioNet account.
2. Paste one script whole and run it. Each script has several steps (temporary tables); take the results from the **last** step ("VIEW RESULTS" of the final statement).
3. Every script returns aggregate tables only. Small cells are suppressed where noted in the script.

The bootstrap uses a fixed seed (20261203) and 5,000 replicates inside BigQuery.

## Protocol record

| Item | Content |
| --- | --- |
| Protocol | Version 1.0, locked 3 December 2026, before the final analysis was run |
| Analysis script | `siroz_analiz_v1_0.sql`; after locking, two syntax errors (a name clash and a grouping clause) were corrected without changing any definition |
| Aggregate outputs viewed before locking | Carrier load by ICU label and by sodium group (withdrawn when the composition source changed); drug-level diluent variation, period breakdown and baseline sodium linkage; carrier volumes, mortality and measurement availability by period and group; linkage coverage, coverage by sodium class and indeterminate volume per patient, with ICU label versus prescription agreement; dictionary reconciliation, tolerance sensitivity, product combinations and record integrity |
| Post hoc audits | `siroz_hakem6_ek_denetim.sql`, `siroz_hakem7_kapsam_denetimi.sql`; they do not change any primary estimate |

Verify file integrity with `sha256sum -c SHA256SUMS.txt`.

## Data use

MIMIC-IV is distributed under the PhysioNet Credentialed Health Data License. Do not share patient-level output from these scripts.

## Citation

If you use this code, please cite the paper above and MIMIC-IV:

- Johnson A, Bulgarelli L, Pollard T, et al. MIMIC-IV (version 3.1). PhysioNet. 2024. https://doi.org/10.13026/kpb9-mt58
- Johnson AEW, Bulgarelli L, Shen L, et al. MIMIC-IV, a freely accessible electronic health record dataset. Sci Data. 2023;10:1.
- Goldberger AL, Amaral LAN, Glass L, et al. PhysioBank, PhysioToolkit, and PhysioNet. Circulation. 2000;101(23):e215-e220.

## Contact

Özkul Yılmaz Çolak, Ondokuz Mayıs University, ozkulyilmaz.colak@omu.edu.tr

## License

Code: MIT License (see `LICENSE`).
