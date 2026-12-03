-- =====================================================================
-- siroz_hakem7_kapsam_denetimi.sql   (MIMIC-IV v3.1, Google BigQuery)
-- Yedinci tur hakem raporu icin EK DENETIM (post hoc, betimleyici).
-- Adim 1-6 kilitli analiz betiginin (siroz_analiz_v1_0.sql) birebir aynisidir;
-- birincil sonuclari DEGISTIRMEZ. Son adim yalnizca toplu tablolar dondurur.
--
-- Cikti bolumleri
--  C1  tum MIMIC-IV YB yatislari: yil bandina ve birime gore ICU olay tablolarinin kapsami   (R1)
--  C2  kohort (kayitli / kayit yok): stay_id ile her ICU olay tablosunda kayit var mi;
--      ayni hadm_id altinda baska stay_id'de inputevents var mi                             (R1)
--  C3  ingredientevents su kaydi ile tasiyici hacmi karsilastirmasi (order duzeyi)          (R5)
--  C4  cakisan ilac anahtarlari icin duyarlilik: belirsiz say / cikar                         (R3)
--  C5  cakisan anahtarlarda YB adi x recete adi x urun gucu x bilesim, hacme gore           (R3)
--  C6  bagli recetelerde ADDITIVE satirlari: pay ve en sik katkilar                          (R4)
--  C7  siniflanan bilesimlerde BASE urun adi, gucu ve NDC, hacme gore                         (R4)
--
-- COK ADIMLI BETIK: sonucu EN SON adimin "VIEW RESULTS" dugmesinden alin.
-- =====================================================================

-- ------------------------------------------------------------------ 1. kohort
CREATE TEMP TABLE kn AS
WITH
siroz AS (
  SELECT DISTINCT hadm_id
  FROM `physionet-data.mimiciv_3_1_hosp.diagnoses_icd`
  WHERE (icd_version = 9  AND icd_code IN ('5712', '5715', '5716'))
     OR (icd_version = 10 AND (icd_code LIKE 'K703%'
                               OR icd_code IN ('K717', 'K743', 'K744', 'K745')
                               OR icd_code LIKE 'K746%'))
),
tani AS (
  SELECT hadm_id,
    MAX(IF((icd_version = 9  AND icd_code IN ('5856', 'V4511'))
        OR (icd_version = 10 AND (icd_code = 'N186' OR icd_code LIKE 'Z992%')), 1, 0)) AS sdbh
  FROM `physionet-data.mimiciv_3_1_hosp.diagnoses_icd`
  WHERE hadm_id IN (SELECT hadm_id FROM siroz)
  GROUP BY hadm_id
),
nakil AS (
  SELECT DISTINCT hadm_id
  FROM `physionet-data.mimiciv_3_1_hosp.procedures_icd`
  WHERE (icd_version = 9  AND icd_code IN ('5051', '5059'))
     OR (icd_version = 10 AND icd_code LIKE '0FY0%')
),
kohort AS (
  SELECT i.subject_id, i.hadm_id, i.stay_id, i.intime, i.outtime, i.first_careunit,
    a.dischtime, a.deathtime, a.admission_type, p.gender,
    p.anchor_age + (EXTRACT(YEAR FROM i.intime) - p.anchor_year) AS yas,
    CAST(SUBSTR(p.anchor_year_group, 1, 4) AS INT64) + (EXTRACT(YEAR FROM i.intime) - p.anchor_year) AS bant_alt,
    CAST(SUBSTR(p.anchor_year_group, -4) AS INT64)   + (EXTRACT(YEAR FROM i.intime) - p.anchor_year) AS bant_ust
  FROM `physionet-data.mimiciv_3_1_icu.icustays` i
  JOIN `physionet-data.mimiciv_3_1_hosp.patients` p ON i.subject_id = p.subject_id
  JOIN `physionet-data.mimiciv_3_1_hosp.admissions` a ON i.hadm_id = a.hadm_id
  JOIN tani t ON i.hadm_id = t.hadm_id
  WHERE p.anchor_age >= 18
    AND t.sdbh = 0
    AND i.hadm_id NOT IN (SELECT hadm_id FROM nakil)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY i.subject_id ORDER BY i.intime) = 1
),
k AS (
  SELECT * FROM kohort WHERE bant_alt >= 2014
),
lab_map AS (
  SELECT itemid,
    CASE WHEN LOWER(label) = 'sodium' AND category = 'Chemistry' THEN 'na'
         WHEN LOWER(label) = 'glucose' AND category = 'Chemistry' THEN 'glu'
         WHEN LOWER(label) = 'creatinine' AND category = 'Chemistry' THEN 'kreat'
         WHEN LOWER(label) = 'bilirubin, total' AND category = 'Chemistry' THEN 'bili'
         WHEN LOWER(label) = 'inr(pt)' THEN 'inr' END AS lab
  FROM `physionet-data.mimiciv_3_1_hosp.d_labitems`
  WHERE fluid = 'Blood'
),
lab_ham AS (
  SELECT k.stay_id, m.lab, l.valuenum, l.charttime
  FROM k
  JOIN `physionet-data.mimiciv_3_1_hosp.labevents` l ON l.subject_id = k.subject_id
  JOIN lab_map m ON l.itemid = m.itemid
  WHERE m.lab IS NOT NULL AND l.valuenum IS NOT NULL
    AND l.charttime >= DATETIME_SUB(k.intime, INTERVAL 24 HOUR)
    AND l.charttime <  k.intime
    AND (l.hadm_id = k.hadm_id OR l.hadm_id IS NULL)
    AND NOT (m.lab = 'na' AND (l.valuenum < 90 OR l.valuenum > 200))
),
son AS (
  SELECT stay_id, lab, ARRAY_AGG(STRUCT(valuenum AS v, charttime AS t) ORDER BY charttime DESC LIMIT 1)[OFFSET(0)] AS s
  FROM lab_ham GROUP BY stay_id, lab
),
bz AS (
  SELECT stay_id,
    MAX(IF(lab = 'na', s.v, NULL)) AS na0, MAX(IF(lab = 'na', s.t, NULL)) AS na0_t,
    MAX(IF(lab = 'glu', s.v, NULL)) AS glu0, MAX(IF(lab = 'kreat', s.v, NULL)) AS kreat0,
    MAX(IF(lab = 'bili', s.v, NULL)) AS bili0, MAX(IF(lab = 'inr', s.v, NULL)) AS inr0
  FROM son GROUP BY stay_id
)
SELECT k.*, bz.na0, DATETIME_DIFF(k.intime, bz.na0_t, MINUTE) / 60 AS na0_saat_once,
  bz.glu0, bz.kreat0, bz.bili0, bz.inr0,
  CASE WHEN bz.na0 IS NULL THEN '0_olcum_yok'
       WHEN bz.na0 < 125   THEN '1_lt125'
       WHEN bz.na0 < 135   THEN '2_125_lt135'
       WHEN bz.na0 <= 145  THEN '3_135_145'
       ELSE '4_gt145' END AS na_grup
FROM k LEFT JOIN bz ON k.stay_id = bz.stay_id;

-- ------------------------------------------------------------------ 2. YB cozucu orderlari
CREATE TEMP TABLE mvo AS
WITH
ie_tum AS (
  SELECT kn.stay_id, kn.intime, kn.outtime, kn.deathtime, x.orderid, LOWER(d.label) AS lbl, x.amount, LOWER(x.amountuom) AS birim,
    x.ordercomponenttypedescription AS bilesen, x.statusdescription AS durum,
    x.starttime, x.endtime, DATETIME_DIFF(x.endtime, x.starttime, SECOND) AS sure_sn
  FROM kn
  JOIN `physionet-data.mimiciv_3_1_icu.inputevents` x ON kn.stay_id = x.stay_id
  JOIN `physionet-data.mimiciv_3_1_icu.d_items` d ON x.itemid = d.itemid
  WHERE x.starttime <  DATETIME_ADD(kn.intime, INTERVAL 72 HOUR)
    AND x.endtime   >= kn.intime
),
ie AS (
  -- pencere sonu: min(24 veya 72 saat, YB cikisi, olum); inputevents YB disinda kayit tutmaz
  SELECT *,
    LEAST(DATETIME_ADD(intime, INTERVAL 24 HOUR), outtime, IFNULL(deathtime, DATETIME '9999-12-31 00:00:00')) AS son24,
    LEAST(DATETIME_ADD(intime, INTERVAL 72 HOUR), outtime, IFNULL(deathtime, DATETIME '9999-12-31 00:00:00')) AS son72
  FROM ie_tum
  WHERE IFNULL(durum, '') != 'Rewritten'
),
ie2 AS (
  SELECT *,
    CASE WHEN sure_sn <= 0 THEN IF(starttime >= intime AND starttime < son24, 1.0, 0.0)
         ELSE GREATEST(0.0, SAFE_DIVIDE(DATETIME_DIFF(LEAST(endtime, son24), GREATEST(starttime, intime), SECOND), sure_sn)) END AS kesir24,
    CASE WHEN sure_sn <= 0 THEN IF(starttime >= intime AND starttime < son72, 1.0, 0.0)
         ELSE GREATEST(0.0, SAFE_DIVIDE(DATETIME_DIFF(LEAST(endtime, son72), GREATEST(starttime, intime), SECOND), sure_sn)) END AS kesir72
  FROM ie
),
mv_cozucu AS (
  SELECT stay_id, orderid, ANY_VALUE(lbl) AS tasiyici,
    SUM(amount * kesir24) AS ml24, SUM(amount * kesir72) AS ml72, MIN(starttime) AS bas
  FROM ie2
  WHERE bilesen = 'Mixed solution' AND birim = 'ml' AND amount > 0 AND kesir72 > 0
  GROUP BY stay_id, orderid
),
mv_ana AS (
  SELECT stay_id, orderid, ANY_VALUE(lbl) AS ilac
  FROM ie2 WHERE bilesen = 'Main order parameter'
  GROUP BY stay_id, orderid
)
SELECT c.stay_id, c.orderid, c.tasiyici, c.ml24, c.ml72, c.bas,
  a.ilac, REGEXP_EXTRACT(a.ilac, r'[a-z]{4,}') AS anahtar,
  kn.hadm_id, kn.na_grup, CONCAT(CAST(kn.bant_alt AS STRING), '-', CAST(kn.bant_ust AS STRING)) AS bant,
  CASE WHEN REGEXP_CONTAINS(IFNULL(a.ilac, ''), r'propofol|clevidipine') THEN 'C_lipid'
       WHEN REGEXP_CONTAINS(IFNULL(a.ilac, ''), r'crrt') THEN 'D_CRRT'
       WHEN c.tasiyici = 'sterile water' THEN 'E_steril_su'
       ELSE 'AB_sulu' END AS sinif,
  CASE WHEN c.tasiyici = 'dextrose 5%' THEN 'D5W'
       WHEN c.tasiyici = 'nacl 0.9%'   THEN 'NACL09'
       ELSE 'BELIRSIZ' END AS c_mv
FROM mv_cozucu c
LEFT JOIN mv_ana a ON c.stay_id = a.stay_id AND c.orderid = a.orderid
JOIN kn ON c.stay_id = kn.stay_id;

-- ------------------------------------------------------------------ 3. eczane bilesimi (sozluk v1.0)
CREATE TEMP TABLE rxb AS
WITH
rx AS (
  SELECT r.hadm_id, r.pharmacy_id, r.drug_type, r.starttime, r.stoptime,
    LOWER(r.drug) AS ad, LOWER(IFNULL(r.prod_strength, '')) AS guc, UPPER(IFNULL(r.route, '')) AS yol
  FROM `physionet-data.mimiciv_3_1_hosp.prescriptions` r
  JOIN kn ON r.hadm_id = kn.hadm_id
  WHERE r.starttime < DATETIME_ADD(kn.intime, INTERVAL 78 HOUR)
    AND COALESCE(r.stoptime, DATETIME_ADD(r.starttime, INTERVAL 24 HOUR)) >= DATETIME_SUB(kn.intime, INTERVAL 6 HOUR)
),
rx_main AS (
  SELECT hadm_id, pharmacy_id, MIN(starttime) AS starttime, MAX(stoptime) AS stoptime,
    ANY_VALUE(REGEXP_EXTRACT(ad, r'[a-z]{4,}')) AS anahtar, ANY_VALUE(ad) AS main_ad, ANY_VALUE(guc) AS main_guc
  FROM rx WHERE drug_type = 'MAIN' AND yol LIKE 'IV%'
  GROUP BY hadm_id, pharmacy_id
),
rx_baz AS (
  SELECT hadm_id, pharmacy_id,
    STRING_AGG(DISTINCT ad, ' + ' ORDER BY ad) AS baz,
    STRING_AGG(DISTINCT guc, ' + ' ORDER BY guc) AS baz_guc
  FROM rx WHERE drug_type = 'BASE'
  GROUP BY hadm_id, pharmacy_id
),
s AS (
  SELECT m.*, b.baz, b.baz_guc,
    CASE
      WHEN REGEXP_CONTAINS(m.main_ad, r'metronidazole') AND REGEXP_CONTAINS(m.main_guc, r'premix') THEN 'METRO_PREMIKS'
      WHEN b.baz IS NULL THEN 'BELIRSIZ'
      WHEN REGEXP_CONTAINS(b.baz, r'dextrose|d5w') AND REGEXP_CONTAINS(b.baz, r'sodium chloride|nacl|saline|\bns\b|0\.45') THEN 'BELIRSIZ'
      WHEN REGEXP_CONTAINS(b.baz, r'sterile water') THEN 'BELIRSIZ'
      WHEN REGEXP_CONTAINS(b.baz, r'0\.83') THEN 'NACL083'
      WHEN REGEXP_CONTAINS(b.baz, r'0\.45|1/2') THEN 'NACL045'
      WHEN REGEXP_CONTAINS(b.baz, r'dextrose|d5w') THEN 'D5W'
      WHEN REGEXP_CONTAINS(b.baz, r'sodium chloride|nacl|saline|\bns\b') THEN 'NACL09'
      ELSE 'BELIRSIZ'
    END AS bil
  FROM rx_main m
  LEFT JOIN rx_baz b ON m.hadm_id = b.hadm_id AND m.pharmacy_id = b.pharmacy_id
)
SELECT *,
  IF(bil = 'BELIRSIZ' AND REGEXP_CONTAINS(IFNULL(baz_guc, ''), r'send vial')
     AND REGEXP_CONTAINS(main_ad, r'cefepime|ceftriaxone|pantoprazole'), 'NACL09', bil) AS bil_sv
FROM s;

-- ------------------------------------------------------------------ 4. order duzeyinde eslestirme
CREATE TEMP TABLE eo AS
WITH
aday AS (
  SELECT o.stay_id, o.orderid, r.bil, r.bil_sv,
    o.bas >= r.starttime AND o.bas <= COALESCE(r.stoptime, DATETIME_ADD(r.starttime, INTERVAL 24 HOUR)) AS t0,
    o.bas >= DATETIME_SUB(r.starttime, INTERVAL 2 HOUR)
      AND o.bas <= DATETIME_ADD(COALESCE(r.stoptime, DATETIME_ADD(r.starttime, INTERVAL 24 HOUR)), INTERVAL 2 HOUR) AS t2
  FROM mvo o
  JOIN rxb r
    ON r.hadm_id = o.hadm_id AND r.anahtar = o.anahtar
   AND o.bas >= DATETIME_SUB(r.starttime, INTERVAL 4 HOUR)
   AND o.bas <= DATETIME_ADD(COALESCE(r.stoptime, DATETIME_ADD(r.starttime, INTERVAL 24 HOUR)), INTERVAL 4 HOUR)
),
oz AS (
  SELECT stay_id, orderid,
    COUNT(DISTINCT IF(t0, bil, NULL)) AS n0, ANY_VALUE(IF(t0, bil, NULL)) AS b0,
    COUNT(DISTINCT IF(t2, bil, NULL)) AS n2, ANY_VALUE(IF(t2, bil, NULL)) AS b2,
    COUNT(DISTINCT bil) AS n4, ANY_VALUE(bil) AS b4,
    COUNT(DISTINCT IF(t2, bil_sv, NULL)) AS nsv, ANY_VALUE(IF(t2, bil_sv, NULL)) AS bsv
  FROM aday GROUP BY stay_id, orderid
)
SELECT o.*,
  IF(z.n0 = 1, z.b0, 'BELIRSIZ') AS c0,
  IF(z.n2 = 1, z.b2, 'BELIRSIZ') AS c2,
  IF(z.n4 = 1, z.b4, 'BELIRSIZ') AS c4,
  IF(z.nsv = 1, z.bsv, 'BELIRSIZ') AS csv,
  CASE WHEN z.n2 IS NULL OR z.n2 = 0 THEN '3_eslesme_yok'
       WHEN z.n2 = 1 THEN '1_tek_bilesim'
       ELSE '2_celiskili' END AS durum2
FROM mvo o
LEFT JOIN oz z ON o.stay_id = z.stay_id AND o.orderid = z.orderid;

-- ------------------------------------------------------------------ 5. eMAR destegi (order duzeyinde bayrak)
CREATE TEMP TABLE emo AS
WITH emar_k AS (
  SELECT e.hadm_id, e.charttime, REGEXP_EXTRACT(LOWER(e.medication), r'[a-z]{4,}') AS anahtar
  FROM `physionet-data.mimiciv_3_1_hosp.emar` e
  JOIN kn ON e.hadm_id = kn.hadm_id
  WHERE e.charttime >= DATETIME_SUB(kn.intime, INTERVAL 2 HOUR)
    AND e.charttime <  DATETIME_ADD(kn.intime, INTERVAL 74 HOUR)
    AND REGEXP_CONTAINS(IFNULL(e.event_txt, ''), r'Administered|Started|Restarted|Applied')
)
SELECT DISTINCT o.stay_id, o.orderid
FROM eo o
JOIN emar_k e ON e.hadm_id = o.hadm_id AND e.anahtar = o.anahtar
 AND ABS(DATETIME_DIFF(e.charttime, o.bas, MINUTE)) <= 120;

-- ------------------------------------------------------------------ 6. hasta duzeyi, varyant ve olcu (uzun)
CREATE TEMP TABLE hm AS
WITH
ho AS (
  SELECT e.stay_id, v.varyant, v.V,
    CASE v.c WHEN 'D5W' THEN 0.0 WHEN 'NACL09' THEN 154.0 WHEN 'NACL083' THEN 142.0
             WHEN 'NACL045' THEN 77.0 WHEN 'METRO_PREMIKS' THEN 140.0 END AS na,
    CASE v.c WHEN 'D5W' THEN 0.0 WHEN 'NACL09' THEN 154.0 WHEN 'NACL083' THEN 142.0
             WHEN 'NACL045' THEN 77.0 WHEN 'METRO_PREMIKS' THEN 135.0 END AS cl
  FROM eo e, UNNEST([
    STRUCT('P_24s_tol2' AS varyant, e.ml24 AS V, e.c2 AS c),
    STRUCT('S1_tol0', e.ml24, e.c0),
    STRUCT('S1_tol4', e.ml24, e.c4),
    STRUCT('S4_sendvial_NaCl', e.ml24, e.csv),
    STRUCT('S3_YB_etiketi', e.ml24, e.c_mv),
    STRUCT('S6_72s', e.ml72, e.c2)
  ]) v
  WHERE e.sinif = 'AB_sulu' AND v.V > 0
),
ag AS (
  SELECT stay_id, varyant, SUM(V) AS vol,
    SUM(IF(na IS NULL, V, 0)) AS u,
    SUM(IF(na IS NOT NULL AND na < 140, V * (1 - na / 140), 0)) AS kpos,
    SUM(IF(na IS NOT NULL AND na > 140, V * (1 - na / 140), 0)) AS kneg,
    SUM(IF(na IS NOT NULL, V * na / 1000, 0)) AS kna,
    SUM(IF(cl IS NOT NULL, V * cl / 1000, 0)) AS kcl
  FROM ho GROUP BY stay_id, varyant
),
i24 AS (
  SELECT x.stay_id, COUNT(*) AS n
  FROM `physionet-data.mimiciv_3_1_icu.inputevents` x
  JOIN kn ON x.stay_id = kn.stay_id
  WHERE x.starttime < DATETIME_ADD(kn.intime, INTERVAL 24 HOUR) AND x.endtime >= kn.intime
  GROUP BY x.stay_id
),
crrt_hasta AS (
  SELECT DISTINCT stay_id FROM eo WHERE sinif = 'D_CRRT' AND ml24 > 0
),
pt AS (
  SELECT kn.stay_id, kn.na_grup,
    IF(i24.stay_id IS NULL, 0, 1) AS kayit,
    IF(ch.stay_id IS NULL, 0, 1) AS crrt
  FROM kn
  LEFT JOIN i24 ON kn.stay_id = i24.stay_id
  LEFT JOIN crrt_hasta ch ON kn.stay_id = ch.stay_id
),
hp AS (
  SELECT pt.*, v AS varyant,
    IFNULL(ag.vol, 0) AS vol, IFNULL(ag.u, 0) AS u, IFNULL(ag.kpos, 0) AS kpos, IFNULL(ag.kneg, 0) AS kneg,
    IFNULL(ag.kna, 0) AS kna, IFNULL(ag.kcl, 0) AS kcl
  FROM pt
  CROSS JOIN UNNEST(['P_24s_tol2', 'S1_tol0', 'S1_tol4', 'S4_sendvial_NaCl', 'S3_YB_etiketi', 'S6_72s']) AS v
  LEFT JOIN ag ON ag.stay_id = pt.stay_id AND ag.varyant = v
)
SELECT stay_id, na_grup, kayit, crrt, varyant, vol, m.olcu, m.K, m.L, m.H
FROM hp, UNNEST([
  STRUCT('1_net_EFW140_ml' AS olcu, kpos + kneg AS K, kpos + kneg - 0.1 * u AS L, kpos + kneg + u AS H),
  STRUCT('2_pozitif_EFW140_ml', kpos, kpos, kpos + u),
  STRUCT('3_negatif_katki_buyukluk_ml', -kneg, -kneg, -kneg + 0.1 * u),
  STRUCT('4_toplam_sulu_hacim_ml', vol, vol, vol),
  STRUCT('5_belirsiz_hacim_ml', u, u, u),
  STRUCT('6_Na_yuku_mmol', kna, kna, kna + 0.154 * u),
  STRUCT('7_Cl_yuku_mmol', kcl, kcl, kcl + 0.154 * u)
]) AS m;


-- ------------------------------------------------------------------ C. yedinci tur denetim ciktisi
WITH
tum_yb AS (
  SELECT i.stay_id, i.hadm_id, IFNULL(i.first_careunit, '-') AS birim,
    CAST(SUBSTR(p.anchor_year_group, 1, 4) AS INT64) + (EXTRACT(YEAR FROM i.intime) - p.anchor_year) AS b_alt,
    CAST(SUBSTR(p.anchor_year_group, -4) AS INT64)   + (EXTRACT(YEAR FROM i.intime) - p.anchor_year) AS b_ust
  FROM `physionet-data.mimiciv_3_1_icu.icustays` i
  JOIN `physionet-data.mimiciv_3_1_hosp.patients` p ON p.subject_id = i.subject_id
),
ie_stay  AS (SELECT DISTINCT stay_id FROM `physionet-data.mimiciv_3_1_icu.inputevents`),
ce_stay  AS (SELECT DISTINCT stay_id FROM `physionet-data.mimiciv_3_1_icu.chartevents`),
oe_stay  AS (SELECT DISTINCT stay_id FROM `physionet-data.mimiciv_3_1_icu.outputevents`),
pe_stay  AS (SELECT DISTINCT stay_id FROM `physionet-data.mimiciv_3_1_icu.procedureevents`),
ing_stay AS (SELECT DISTINCT stay_id FROM `physionet-data.mimiciv_3_1_icu.ingredientevents`),
ie_hadm  AS (SELECT DISTINCT hadm_id FROM `physionet-data.mimiciv_3_1_icu.inputevents`),
yb_kap AS (
  SELECT t.*, CONCAT(CAST(t.b_alt AS STRING), '-', CAST(t.b_ust AS STRING)) AS bant,
    IF(t.b_alt >= 2019, '2019 ve sonrasi', '2019 oncesi') AS donem,
    IF(ie.stay_id IS NULL, 0, 1) AS f_ie, IF(ce.stay_id IS NULL, 0, 1) AS f_ce,
    IF(oe.stay_id IS NULL, 0, 1) AS f_oe, IF(pe.stay_id IS NULL, 0, 1) AS f_pe,
    IF(ig.stay_id IS NULL, 0, 1) AS f_ing,
    IF(ih.hadm_id IS NULL, 0, 1) AS f_ie_hadm
  FROM tum_yb t
  LEFT JOIN ie_stay ie ON ie.stay_id = t.stay_id
  LEFT JOIN ce_stay ce ON ce.stay_id = t.stay_id
  LEFT JOIN oe_stay oe ON oe.stay_id = t.stay_id
  LEFT JOIN pe_stay pe ON pe.stay_id = t.stay_id
  LEFT JOIN ing_stay ig ON ig.stay_id = t.stay_id
  LEFT JOIN ie_hadm ih ON ih.hadm_id = t.hadm_id
),
grp AS (SELECT DISTINCT stay_id, IF(kayit = 1, 'kayitli', 'kayit_yok') AS grup FROM hm),
aday2 AS (
  SELECT o.stay_id, o.orderid, o.ml24, o.c2, o.durum2, o.anahtar, o.ilac,
    r.pharmacy_id, r.bil, r.main_ad, r.main_guc, r.baz, r.baz_guc
  FROM eo o
  JOIN rxb r
    ON r.hadm_id = o.hadm_id AND r.anahtar = o.anahtar
   AND o.bas >= DATETIME_SUB(r.starttime, INTERVAL 2 HOUR)
   AND o.bas <= DATETIME_ADD(COALESCE(r.stoptime, DATETIME_ADD(r.starttime, INTERVAL 24 HOUR)), INTERVAL 2 HOUR)
  WHERE o.sinif = 'AB_sulu' AND o.ml24 > 0
),
rx_ek AS (
  SELECT r.pharmacy_id,
    STRING_AGG(DISTINCT IF(r.drug_type = 'ADDITIVE', LOWER(r.drug), NULL), ' + ' ORDER BY IF(r.drug_type = 'ADDITIVE', LOWER(r.drug), NULL)) AS katki,
    STRING_AGG(DISTINCT IF(r.drug_type = 'BASE', r.ndc, NULL), ' + ' ORDER BY IF(r.drug_type = 'BASE', r.ndc, NULL)) AS baz_ndc
  FROM `physionet-data.mimiciv_3_1_hosp.prescriptions` r
  WHERE r.pharmacy_id IN (SELECT DISTINCT pharmacy_id FROM aday2)
  GROUP BY r.pharmacy_id
),
ord_ek AS (
  SELECT a.stay_id, a.orderid, ANY_VALUE(a.ml24) AS ml24, ANY_VALUE(a.c2) AS c2,
    MAX(IF(x.katki IS NOT NULL, 1, 0)) AS katkili,
    ANY_VALUE(x.katki) AS katki_ornek
  FROM aday2 a
  LEFT JOIN rx_ek x ON x.pharmacy_id = a.pharmacy_id
  GROUP BY a.stay_id, a.orderid
),
ord_baz AS (
  SELECT a.stay_id, a.orderid, ANY_VALUE(a.ml24) AS ml24, ANY_VALUE(a.c2) AS c2,
    ANY_VALUE(IFNULL(a.baz, '(yok)')) AS baz, ANY_VALUE(IFNULL(a.baz_guc, '')) AS baz_guc,
    ANY_VALUE(IFNULL(x.baz_ndc, '-')) AS baz_ndc
  FROM aday2 a
  LEFT JOIN rx_ek x ON x.pharmacy_id = a.pharmacy_id
  WHERE a.durum2 = '1_tek_bilesim' AND a.c2 != 'BELIRSIZ' AND a.bil = a.c2
  GROUP BY a.stay_id, a.orderid
),
ie_su AS (
  SELECT g.stay_id, g.orderid, SUM(g.amount) AS su_ml
  FROM `physionet-data.mimiciv_3_1_icu.ingredientevents` g
  JOIN `physionet-data.mimiciv_3_1_icu.d_items` d ON d.itemid = g.itemid
  WHERE g.stay_id IN (SELECT stay_id FROM kn)
    AND REGEXP_CONTAINS(LOWER(d.label), r'water')
    AND LOWER(IFNULL(g.amountuom, '')) = 'ml'
    AND IFNULL(g.statusdescription, '') != 'Rewritten'
  GROUP BY g.stay_id, g.orderid
),
ie_tas AS (
  SELECT x.stay_id, x.orderid, SUM(x.amount) AS tas_ml
  FROM `physionet-data.mimiciv_3_1_icu.inputevents` x
  WHERE x.stay_id IN (SELECT stay_id FROM kn)
    AND x.ordercomponenttypedescription = 'Mixed solution'
    AND LOWER(IFNULL(x.amountuom, '')) = 'ml' AND x.amount > 0
    AND IFNULL(x.statusdescription, '') != 'Rewritten'
  GROUP BY x.stay_id, x.orderid
),
su_kars AS (
  SELECT e.stay_id, e.orderid, e.c2, t.tas_ml, s.su_ml, SAFE_DIVIDE(s.su_ml, t.tas_ml) AS oran
  FROM eo e
  JOIN ie_tas t ON t.stay_id = e.stay_id AND t.orderid = e.orderid
  LEFT JOIN ie_su s ON s.stay_id = e.stay_id AND s.orderid = e.orderid
  WHERE e.sinif = 'AB_sulu' AND e.ml24 > 0
),
cak_o AS (
  SELECT e.stay_id, e.ml24 AS V, e.c2,
    e.anahtar IN ('heparin', 'ampicillin', 'piperacillin', 'phenylephrine', 'insulin') AS cakisan
  FROM eo e WHERE e.sinif = 'AB_sulu' AND e.ml24 > 0
),
cak_v AS (
  SELECT stay_id, v.varyant, v.V,
    CASE v.c WHEN 'D5W' THEN 0.0 WHEN 'NACL09' THEN 154.0 WHEN 'NACL083' THEN 142.0
             WHEN 'NACL045' THEN 77.0 WHEN 'METRO_PREMIKS' THEN 140.0 END AS na
  FROM cak_o, UNNEST([
    STRUCT('belirsiz_say' AS varyant, V AS V, IF(cakisan, 'BELIRSIZ', c2) AS c),
    STRUCT('cikar', IF(cakisan, 0.0, V), c2)
  ]) v
  WHERE v.V > 0
),
cak_ag AS (
  SELECT stay_id, varyant, SUM(V) AS vol, SUM(IF(na IS NULL, V, 0)) AS u,
    SUM(IF(na IS NOT NULL, V * (1 - na / 140), 0)) AS d,
    SUM(IF(na IS NOT NULL, V * na / 1000, 0)) AS dna
  FROM cak_v GROUP BY stay_id, varyant
),
cak_p AS (
  SELECT p.stay_id, v AS varyant, IFNULL(a.vol, 0) AS vol, IFNULL(a.u, 0) AS u, IFNULL(a.d, 0) AS d, IFNULL(a.dna, 0) AS dna
  FROM (SELECT DISTINCT stay_id FROM hm WHERE kayit = 1) p
  CROSS JOIN UNNEST(['belirsiz_say', 'cikar']) AS v
  LEFT JOIN cak_ag a ON a.stay_id = p.stay_id AND a.varyant = v
),
cak_det AS (
  SELECT a.anahtar, IFNULL(a.ilac, '-') AS ilac, IFNULL(a.main_ad, '-') AS recete, IFNULL(a.main_guc, '-') AS guc,
    a.bil, a.c2, a.stay_id, a.orderid, a.ml24
  FROM aday2 a
  WHERE a.anahtar IN ('heparin', 'ampicillin', 'piperacillin', 'phenylephrine', 'insulin')
),
sonuc AS (
  -- C1 tum MIMIC-IV YB yatislari, yil bandina gore
  SELECT 'C1_bant' AS bolum, bant AS k1, '' AS k2, '' AS k3, COUNT(*) AS n,
    AVG(f_ie) AS v1, AVG(f_ce) AS v2, AVG(f_oe) AS v3, AVG(f_pe) AS v4, AVG(f_ing) AS v5,
    AVG(IF(f_ie = 0, f_ie_hadm, NULL)) AS v6, CAST(NULL AS FLOAT64) AS v7, CAST(NULL AS FLOAT64) AS v8,
    'n YB yatisi; v1 inputevents, v2 chartevents, v3 outputevents, v4 procedureevents, v5 ingredientevents kaydi olan pay; v6 inputevents yok iken ayni hadm_id altinda inputevents olan pay' AS ek
  FROM yb_kap GROUP BY bant
  UNION ALL
  SELECT 'C1_birim', donem, birim, '', COUNT(*),
    AVG(f_ie), AVG(f_ce), AVG(f_oe), AVG(f_pe), AVG(f_ing), NULL, NULL, NULL,
    'tum YB yatislari; donem = yaklasik bant alt siniri 2019 ve sonrasi / oncesi'
  FROM yb_kap GROUP BY donem, birim

  -- C2 kohort
  UNION ALL
  SELECT 'C2_kohort', g.grup, '', '', COUNT(*),
    AVG(y.f_ie), AVG(y.f_ce), AVG(y.f_oe), AVG(y.f_pe), AVG(y.f_ing),
    AVG(IF(y.f_ie = 0, y.f_ie_hadm, NULL)), NULL, NULL,
    'stay_id ile, YB yatisinin tamaminda; v1-v5 C1 ile ayni; v6 inputevents yok iken ayni hadm_id altinda inputevents olan pay'
  FROM grp g JOIN yb_kap y ON y.stay_id = g.stay_id
  GROUP BY g.grup
  UNION ALL
  SELECT 'C2_kohort_bant', g.grup, y.bant, '', COUNT(*),
    AVG(y.f_ie), AVG(y.f_ce), AVG(y.f_oe), AVG(y.f_pe), AVG(y.f_ing), NULL, NULL, NULL, 'kohort, yil bandina gore'
  FROM grp g JOIN yb_kap y ON y.stay_id = g.stay_id
  GROUP BY g.grup, y.bant

  -- C3 ingredientevents su kaydi
  UNION ALL
  SELECT 'C3_su', IF(c2 = 'BELIRSIZ', 'kimyasal_belirsiz', 'kimyasal_belirli'), '', '', COUNT(*),
    SUM(tas_ml) / 1000, SUM(IFNULL(su_ml, 0)) / 1000,
    COUNTIF(su_ml IS NOT NULL) / COUNT(*),
    APPROX_QUANTILES(oran, 4)[OFFSET(2)], APPROX_QUANTILES(oran, 4)[OFFSET(1)], APPROX_QUANTILES(oran, 4)[OFFSET(3)],
    SAFE_DIVIDE(COUNTIF(oran BETWEEN 0.9 AND 1.1), COUNTIF(oran IS NOT NULL)), NULL,
    'AB_sulu orderlar, order toplami (pencere disi dahil); v1 tasiyici L, v2 ingredient su L, v3 su kaydi olan order payi, v4 medyan su/tasiyici, v5 Q1, v6 Q3, v7 oran 0.9-1.1 payi'
  FROM su_kars GROUP BY 2

  -- C4 cakisan anahtar duyarliligi (input-recorded kohort, 0-24 s)
  UNION ALL
  SELECT 'C4_cakisma', varyant, '', '', COUNT(*),
    AVG(vol), AVG(u), AVG(d), AVG(d - 0.1 * u), AVG(d + u), AVG(dna), AVG(dna + 0.154 * u), NULL,
    'n hasta; v1 ort sulu hacim, v2 ort U, v3 ort D_net, v4 ort L, v5 ort H, v6 ort D_Na, v7 ort H_Na; cakisan: heparin, ampicillin, piperacillin, phenylephrine, insulin'
  FROM cak_p GROUP BY varyant

  -- C5 cakisan anahtar ayrintisi
  UNION ALL
  SELECT 'C5_cakisma_detay', CONCAT(anahtar, ' | ', ilac), CONCAT(recete, ' | ', guc), CONCAT(bil, ' -> order ', c2),
    COUNT(DISTINCT CONCAT(CAST(stay_id AS STRING), '-', CAST(orderid AS STRING))), SUM(ml24) / 1000,
    NULL, NULL, NULL, NULL, NULL, NULL, NULL,
    'n farkli YB orderi; v1 aday basina L (bir order birden fazla adayla sayilabilir)'
  FROM cak_det GROUP BY anahtar, ilac, recete, guc, bil, c2

  -- C6 ADDITIVE satirlari
  UNION ALL
  SELECT 'C6_additive_bilesim', c2, '', '', COUNT(*), SUM(ml24) / 1000,
    SAFE_DIVIDE(SUM(IF(katkili = 1, ml24, 0)), SUM(ml24)), COUNTIF(katkili = 1) / COUNT(*),
    NULL, NULL, NULL, NULL, NULL, 'n order; v1 L; v2 ADDITIVE satirli aday recetesi olan hacim payi; v3 order payi'
  FROM ord_ek GROUP BY c2
  UNION ALL
  SELECT 'C6_additive_ad', IFNULL(katki_ornek, '-'), c2, '', COUNT(*), SUM(ml24) / 1000,
    NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'katkili orderlarda ornek katki adi; n order; v1 L'
  FROM ord_ek WHERE katkili = 1 GROUP BY katki_ornek, c2

  -- C7 siniflanan bilesimlerde BASE urunleri
  UNION ALL
  SELECT 'C7_baz_urun', c2, baz, CONCAT(baz_guc, ' || NDC ', baz_ndc), COUNT(*), SUM(ml24) / 1000,
    NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'tek bilesimli siniflanan orderlar; n order; v1 L'
  FROM ord_baz GROUP BY c2, baz, baz_guc, baz_ndc
)
SELECT bolum, k1, k2, k3, n,
  ROUND(v1, 4) AS v1, ROUND(v2, 4) AS v2, ROUND(v3, 4) AS v3, ROUND(v4, 4) AS v4,
  ROUND(v5, 4) AS v5, ROUND(v6, 4) AS v6, ROUND(v7, 4) AS v7, ROUND(v8, 4) AS v8, ek
FROM sonuc
WHERE NOT (bolum IN ('C5_cakisma_detay', 'C6_additive_ad', 'C7_baz_urun') AND n < 5)
ORDER BY bolum, k1, v1 DESC;
