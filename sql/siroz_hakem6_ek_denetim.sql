-- =====================================================================
-- siroz_hakem6_ek_denetim.sql   (MIMIC-IV v3.1, Google BigQuery)
-- Altinci tur hakem raporu icin EK DENETIM ciktilari (post hoc, betimleyici).
-- Adim 1-6 kilitli analiz betiginin (siroz_analiz_v1_0.sql) birebir aynisidir;
-- birincil sonuclari DEGISTIRMEZ. Son adim yalnizca toplu denetim tablolari dondurur.
--
-- Cikti bolumleri
--  A1  kayitli vs kayit yok: birim, yil bandi, yatis tipi, sure, olum, ilk input zamani,
--      ilk 24 saatte IV recete / eMAR uygulama kaydi bulunmasi                (M3, M4)
--  A2  yuk dagilimi: SD, IQR, P95, sifir net ve tasiyicisiz pay; 24 s ve 72 s  (M19, m4)
--  A3  akis: aday durumu x kimyasal siniflanabilirlik (Sekil 1)                (M11, M12)
--  A4  aday sayisi, eksik stop zamani, BASE satiri sayisi                       (M7, M8)
--  A5  normalize ilac anahtari: hacim, YB adi ve recete adi cesitliligi        (M7)
--  A6  eMAR: uygulama / diger olay / olay yok; pharmacy_id eslesmesi;
--      emar_detail urun aciklamasi sinifi                                       (M9)
--  A7  yil bandi: order, litre, paydalar, tam ve tuz ailesi uyumu               (M24)
--  A8  metronidazol IV MAIN receteleri: NDC ve urun gucu, yil bandina gore      (M20)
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


-- ------------------------------------------------------------------ A. ek denetim ciktisi
WITH
iv24 AS (
  SELECT DISTINCT kn.stay_id
  FROM kn
  JOIN rxb r ON r.hadm_id = kn.hadm_id
  WHERE r.starttime >= kn.intime AND r.starttime < DATETIME_ADD(kn.intime, INTERVAL 24 HOUR)
),
emar24 AS (
  SELECT DISTINCT kn.stay_id
  FROM kn
  JOIN `physionet-data.mimiciv_3_1_hosp.emar` e ON e.hadm_id = kn.hadm_id
  WHERE e.charttime >= kn.intime AND e.charttime < DATETIME_ADD(kn.intime, INTERVAL 24 HOUR)
    AND REGEXP_CONTAINS(IFNULL(e.event_txt, ''), r'Administered|Started|Restarted|Applied')
),
ilk_input AS (
  SELECT kn.stay_id, MIN(x.starttime) AS t
  FROM kn
  JOIN `physionet-data.mimiciv_3_1_icu.inputevents` x ON x.stay_id = kn.stay_id
  GROUP BY kn.stay_id
),
a1 AS (
  SELECT IF(p.kayit = 1, 'kayitli', 'kayit_yok') AS grup,
    kn.first_careunit, kn.admission_type, CONCAT(CAST(kn.bant_alt AS STRING), '-', CAST(kn.bant_ust AS STRING)) AS bant,
    CAST(kn.yas AS FLOAT64) AS yas,
    DATETIME_DIFF(kn.outtime, kn.intime, MINUTE) / 1440 AS yb_gun,
    DATETIME_DIFF(kn.dischtime, kn.intime, MINUTE) / 1440 AS yb_girisinden_taburcu_gun,
    IF(kn.deathtime IS NOT NULL, 1.0, 0.0) AS hastane_olum,
    IF(kn.deathtime IS NOT NULL AND kn.deathtime <= DATETIME_ADD(kn.outtime, INTERVAL 6 HOUR), 1.0, 0.0) AS yb_olum,
    IF(ii.t IS NULL, NULL, DATETIME_DIFF(ii.t, kn.intime, MINUTE) / 60) AS ilk_input_saat,
    IF(ii.t IS NULL, 0.0, 1.0) AS yb_suresince_input_var,
    IF(iv.stay_id IS NULL, 0.0, 1.0) AS iv_recete_24s,
    IF(em.stay_id IS NULL, 0.0, 1.0) AS emar_uygulama_24s
  FROM kn
  JOIN (SELECT DISTINCT stay_id, kayit FROM hm) p ON p.stay_id = kn.stay_id
  LEFT JOIN ilk_input ii ON ii.stay_id = kn.stay_id
  LEFT JOIN iv24 iv ON iv.stay_id = kn.stay_id
  LEFT JOIN emar24 em ON em.stay_id = kn.stay_id
),
a1_uzun AS (
  SELECT grup, degisken, deger
  FROM a1
  UNPIVOT (deger FOR degisken IN (yas, yb_gun, yb_girisinden_taburcu_gun, hastane_olum, yb_olum,
    ilk_input_saat, yb_suresince_input_var, iv_recete_24s, emar_uygulama_24s))
),
aday_a AS (
  SELECT o.stay_id, o.orderid, o.anahtar, r.pharmacy_id, r.bil, r.main_ad, r.baz,
    r.stoptime IS NULL AS stop_yok
  FROM eo o
  JOIN rxb r
    ON r.hadm_id = o.hadm_id AND r.anahtar = o.anahtar
   AND o.bas >= DATETIME_SUB(r.starttime, INTERVAL 2 HOUR)
   AND o.bas <= DATETIME_ADD(COALESCE(r.stoptime, DATETIME_ADD(r.starttime, INTERVAL 24 HOUR)), INTERVAL 2 HOUR)
  WHERE o.sinif = 'AB_sulu' AND o.ml24 > 0
),
aday_o AS (
  SELECT o.stay_id, o.orderid, ANY_VALUE(o.ml24) AS ml24, ANY_VALUE(o.c2) AS c2,
    COUNT(a.pharmacy_id) AS n_aday, COUNTIF(a.stop_yok) AS n_stop_yok,
    MAX(IFNULL(ARRAY_LENGTH(SPLIT(a.baz, ' + ')), 0)) AS max_baz
  FROM eo o
  LEFT JOIN aday_a a ON a.stay_id = o.stay_id AND a.orderid = o.orderid
  WHERE o.sinif = 'AB_sulu' AND o.ml24 > 0
  GROUP BY o.stay_id, o.orderid
),
anahtar_top AS (
  SELECT IFNULL(anahtar, '(anahtar yok)') AS anahtar
  FROM eo WHERE sinif = 'AB_sulu' AND ml24 > 0
  GROUP BY 1 ORDER BY SUM(ml24) DESC LIMIT 40
),
anahtar_recete AS (
  SELECT IFNULL(anahtar, '(anahtar yok)') AS anahtar,
    COUNT(DISTINCT main_ad) AS n_recete_adi,
    STRING_AGG(DISTINCT main_ad, ' | ' ORDER BY main_ad LIMIT 8) AS recete_adlari
  FROM aday_a GROUP BY 1
),
emar_e AS (
  SELECT e.hadm_id, e.emar_id, e.pharmacy_id, e.charttime,
    REGEXP_EXTRACT(LOWER(e.medication), r'[a-z]{4,}') AS anahtar,
    IFNULL(e.event_txt, '(bos)') AS olay,
    REGEXP_CONTAINS(IFNULL(e.event_txt, ''), r'Administered|Started|Restarted|Applied') AS uyg
  FROM `physionet-data.mimiciv_3_1_hosp.emar` e
  JOIN kn ON e.hadm_id = kn.hadm_id
  WHERE e.charttime >= DATETIME_SUB(kn.intime, INTERVAL 4 HOUR)
    AND e.charttime <  DATETIME_ADD(kn.intime, INTERVAL 26 HOUR)
),
emar_urun AS (
  SELECT d.emar_id,
    MAX(IF(REGEXP_CONTAINS(LOWER(IFNULL(d.product_description, '')), r'dextrose|d5w'), 1, 0)) AS dekstroz,
    MAX(IF(REGEXP_CONTAINS(LOWER(IFNULL(d.product_description, '')), r'sodium chloride|nacl|saline'), 1, 0)) AS tuz
  FROM `physionet-data.mimiciv_3_1_hosp.emar_detail` d
  WHERE d.emar_id IN (SELECT emar_id FROM emar_e)
  GROUP BY d.emar_id
),
emar_es AS (
  SELECT o.stay_id, o.orderid, ee.emar_id, ee.olay, ee.uyg, ee.pharmacy_id,
    ap.pharmacy_id IS NOT NULL AS pid_eslesme
  FROM eo o
  JOIN emar_e ee
    ON ee.hadm_id = o.hadm_id AND ee.anahtar = o.anahtar
   AND ABS(DATETIME_DIFF(ee.charttime, o.bas, MINUTE)) <= 120
  LEFT JOIN (SELECT DISTINCT stay_id, orderid, pharmacy_id FROM aday_a) ap
    ON ap.stay_id = o.stay_id AND ap.orderid = o.orderid AND ap.pharmacy_id = ee.pharmacy_id
  WHERE o.sinif = 'AB_sulu' AND o.ml24 > 0
),
emar_o AS (
  SELECT o.stay_id, o.orderid, ANY_VALUE(o.ml24) AS ml24, ANY_VALUE(o.c2) AS c2, ANY_VALUE(o.c_mv) AS c_mv,
    MAX(IF(s.uyg, 1, 0)) AS uyg,
    MAX(IF(s.emar_id IS NOT NULL AND NOT s.uyg, 1, 0)) AS diger,
    MAX(IF(s.uyg AND s.pid_eslesme, 1, 0)) AS uyg_pid,
    MAX(IF(s.uyg AND s.pid_eslesme, u.dekstroz, 0)) AS urun_dekstroz,
    MAX(IF(s.uyg AND s.pid_eslesme, u.tuz, 0)) AS urun_tuz
  FROM eo o
  LEFT JOIN emar_es s ON s.stay_id = o.stay_id AND s.orderid = o.orderid
  LEFT JOIN emar_urun u ON u.emar_id = s.emar_id
  WHERE o.sinif = 'AB_sulu' AND o.ml24 > 0
  GROUP BY o.stay_id, o.orderid
),
sonuc AS (
  -- A1 kategorik
  SELECT 'A1_kat' AS bolum, grup AS k1, 'birim' AS k2, IFNULL(first_careunit, '-') AS k3, COUNT(*) AS n,
    COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY grup) AS v1,
    CAST(NULL AS FLOAT64) AS v2, CAST(NULL AS FLOAT64) AS v3, CAST(NULL AS FLOAT64) AS v4, CAST(NULL AS FLOAT64) AS v5,
    CAST(NULL AS FLOAT64) AS v6, CAST(NULL AS FLOAT64) AS v7, CAST(NULL AS FLOAT64) AS v8, 'v1 grup ici pay' AS ek
  FROM a1 GROUP BY grup, first_careunit
  UNION ALL
  SELECT 'A1_kat', grup, 'yil_bandi', bant, COUNT(*), COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY grup),
    NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'v1 grup ici pay'
  FROM a1 GROUP BY grup, bant
  UNION ALL
  SELECT 'A1_kat', grup, 'yatis_tipi', IFNULL(admission_type, '-'), COUNT(*), COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY grup),
    NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'v1 grup ici pay'
  FROM a1 GROUP BY grup, admission_type
  -- A1 surekli ve ikili
  UNION ALL
  SELECT 'A1_sur', grup, degisken, '', COUNT(*), AVG(deger), STDDEV_SAMP(deger),
    APPROX_QUANTILES(deger, 4)[OFFSET(2)], APPROX_QUANTILES(deger, 4)[OFFSET(1)], APPROX_QUANTILES(deger, 4)[OFFSET(3)],
    NULL, NULL, NULL, 'n eksik olmayan; v1 ort (ikili ise pay), v2 SD, v3 medyan, v4 Q1, v5 Q3'
  FROM a1_uzun GROUP BY grup, degisken

  -- A2 dagilim (birincil populasyon; 24 s ve 72 s)
  UNION ALL
  SELECT 'A2_dagilim', varyant, g, olcu, COUNT(*),
    STDDEV_SAMP(L), STDDEV_SAMP(H),
    APPROX_QUANTILES(L, 4)[OFFSET(1)], APPROX_QUANTILES(L, 4)[OFFSET(3)],
    APPROX_QUANTILES(H, 4)[OFFSET(1)], APPROX_QUANTILES(H, 4)[OFFSET(3)],
    APPROX_QUANTILES(L, 100)[OFFSET(95)], APPROX_QUANTILES(H, 100)[OFFSET(95)],
    FORMAT('sifir net (L=0 ve H=0) payi %.4f; sulu tasiyici yok payi %.4f; L<0 payi %.4f | v1 SD L, v2 SD H, v3 Q1 L, v4 Q3 L, v5 Q1 H, v6 Q3 H, v7 P95 L, v8 P95 H',
      COUNTIF(L = 0 AND H = 0) / COUNT(*), COUNTIF(vol = 0) / COUNT(*), COUNTIF(L < 0) / COUNT(*))
  FROM hm
  CROSS JOIN UNNEST(['tum', na_grup]) AS g
  WHERE kayit = 1 AND varyant IN ('P_24s_tol2', 'S6_72s')
  GROUP BY varyant, g, olcu

  -- A3 akis: aday durumu x kimyasal siniflanabilirlik
  UNION ALL
  SELECT 'A3_akis', durum2, IF(c2 = 'BELIRSIZ', 'kimyasal_belirsiz', 'kimyasal_belirli'), c2, COUNT(*), SUM(ml24) / 1000,
    NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'AB_sulu 0-24 s; n order; v1 L'
  FROM eo WHERE sinif = 'AB_sulu' AND ml24 > 0
  GROUP BY durum2, c2

  -- A4 aday sayisi ve eksik stop
  UNION ALL
  SELECT 'A4_aday', CASE WHEN n_aday = 0 THEN '0' WHEN n_aday = 1 THEN '1' WHEN n_aday = 2 THEN '2'
                         WHEN n_aday <= 5 THEN '3-5' ELSE '6+' END,
    IF(c2 = 'BELIRSIZ', 'kimyasal_belirsiz', 'kimyasal_belirli'), '', COUNT(*), SUM(ml24) / 1000,
    COUNTIF(n_stop_yok > 0) / COUNT(*), COUNTIF(max_baz > 1) / COUNT(*),
    NULL, NULL, NULL, NULL, NULL,
    'k1 aday recete sayisi (+-2 s); n order; v1 L; v2 adaylardan en az birinde stop yok payi; v3 birden fazla BASE satirli aday payi'
  FROM aday_o GROUP BY 2, 3
  UNION ALL
  SELECT 'A4_stop', 'MAIN IV recete satirlari (kohort, pencere)', bil, '', COUNT(*),
    COUNTIF(stoptime IS NULL) / COUNT(*), NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'n pharmacy_id; v1 stop zamani eksik payi'
  FROM rxb GROUP BY bil

  -- A5 normalize anahtar
  UNION ALL
  SELECT 'A5_anahtar', t.anahtar, '', '', COUNT(*), SUM(e.ml24) / 1000,
    SAFE_DIVIDE(SUM(IF(e.c2 != 'BELIRSIZ', e.ml24, 0)), SUM(e.ml24)),
    COUNT(DISTINCT e.ilac), ANY_VALUE(r.n_recete_adi),
    NULL, NULL, NULL, NULL,
    CONCAT('v1 L; v2 belirli hacim payi; v3 farkli YB ilac adi; v4 farkli aday recete adi | YB: ',
      STRING_AGG(DISTINCT IFNULL(e.ilac, '-'), ' | ' ORDER BY IFNULL(e.ilac, '-') LIMIT 6),
      ' || recete: ', IFNULL(ANY_VALUE(r.recete_adlari), '-'))
  FROM eo e
  JOIN anahtar_top t ON IFNULL(e.anahtar, '(anahtar yok)') = t.anahtar
  LEFT JOIN anahtar_recete r ON r.anahtar = t.anahtar
  WHERE e.sinif = 'AB_sulu' AND e.ml24 > 0
  GROUP BY t.anahtar

  -- A6 eMAR destegi
  UNION ALL
  SELECT 'A6_emar', CONCAT('YB ', c_mv), CONCAT('recete ', c2),
    CASE WHEN uyg_pid = 1 THEN '1_uygulama_pharmacy_id_eslesen'
         WHEN uyg = 1 THEN '2_uygulama_yalniz_ilac_zaman'
         WHEN diger = 1 THEN '3_yalniz_uygulanmadi_veya_diger_olay'
         ELSE '4_emar_kaydi_yok' END,
    COUNT(*), SUM(ml24) / 1000,
    SAFE_DIVIDE(SUM(IF(uyg_pid = 1 AND urun_dekstroz = 1 AND urun_tuz = 0, ml24, 0)), SUM(ml24)),
    SAFE_DIVIDE(SUM(IF(uyg_pid = 1 AND urun_tuz = 1 AND urun_dekstroz = 0, ml24, 0)), SUM(ml24)),
    SAFE_DIVIDE(SUM(IF(uyg_pid = 1 AND urun_tuz = 1 AND urun_dekstroz = 1, ml24, 0)), SUM(ml24)),
    NULL, NULL, NULL, NULL,
    'n order; v1 L; v2-v4 pharmacy_id eslesen uygulamada emar_detail urun aciklamasi: yalniz dekstroz / yalniz tuz / ikisi (hacim payi)'
  FROM emar_o GROUP BY c_mv, c2, 4
  UNION ALL
  SELECT 'A6_olay', olay, '', '', COUNT(DISTINCT CONCAT(CAST(stay_id AS STRING), '-', CAST(orderid AS STRING))),
    NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'n = eslesen eMAR olayi bulunan farkli YB orderi'
  FROM emar_es GROUP BY olay

  -- A7 yil bandi
  UNION ALL
  SELECT 'A7_bant', bant, '', '', COUNT(*), SUM(ml24) / 1000,
    SUM(IF(c2 != 'BELIRSIZ' AND c_mv != 'BELIRSIZ', ml24, 0)) / 1000,
    SAFE_DIVIDE(SUM(IF(c2 != 'BELIRSIZ' AND c_mv != 'BELIRSIZ' AND c_mv = c2, ml24, 0)),
                SUM(IF(c2 != 'BELIRSIZ' AND c_mv != 'BELIRSIZ', ml24, 0))),
    SAFE_DIVIDE(SUM(IF(c2 != 'BELIRSIZ' AND c_mv != 'BELIRSIZ'
                       AND (c_mv = c2 OR (c_mv = 'NACL09' AND c2 IN ('NACL083', 'METRO_PREMIKS'))), ml24, 0)),
                SUM(IF(c2 != 'BELIRSIZ' AND c_mv != 'BELIRSIZ', ml24, 0))),
    SAFE_DIVIDE(SUM(IF(c2 = 'BELIRSIZ', ml24, 0)), SUM(ml24)),
    COUNT(DISTINCT stay_id), NULL, NULL,
    'n order; v1 L; v2 iki kaynakta belirli L (payda); v3 tam uyum; v4 tuz ailesi uyumu (NaCl etiketi = NaCl 0.9/0.83 veya metronidazol premiks); v5 recetede belirsiz payi; v6 hasta'
  FROM eo WHERE sinif = 'AB_sulu' AND ml24 > 0
  GROUP BY bant

  -- A8 metronidazol IV MAIN receteleri
  UNION ALL
  SELECT 'A8_metro', CONCAT(CAST(kn.bant_alt AS STRING), '-', CAST(kn.bant_ust AS STRING)),
    IFNULL(r.ndc, '-'), LOWER(IFNULL(r.prod_strength, '-')), COUNT(DISTINCT r.pharmacy_id),
    NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'n pharmacy_id; YB girisi -6 s ile +24 s arasinda baslayan'
  FROM `physionet-data.mimiciv_3_1_hosp.prescriptions` r
  JOIN kn ON r.hadm_id = kn.hadm_id
  WHERE LOWER(r.drug) LIKE '%metronidazole%' AND r.drug_type = 'MAIN' AND UPPER(IFNULL(r.route, '')) LIKE 'IV%'
    AND r.starttime >= DATETIME_SUB(kn.intime, INTERVAL 6 HOUR)
    AND r.starttime <  DATETIME_ADD(kn.intime, INTERVAL 24 HOUR)
  GROUP BY 2, 3, 4
)
SELECT bolum, k1, k2, k3, n,
  ROUND(v1, 4) AS v1, ROUND(v2, 4) AS v2, ROUND(v3, 4) AS v3, ROUND(v4, 4) AS v4,
  ROUND(v5, 4) AS v5, ROUND(v6, 4) AS v6, ROUND(v7, 4) AS v7, ROUND(v8, 4) AS v8, ek
FROM sonuc
ORDER BY bolum, k1, k2, k3;
