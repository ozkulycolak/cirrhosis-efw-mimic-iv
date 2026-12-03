-- =====================================================================
-- siroz_analiz_v1_0.sql   (MIMIC-IV v3.1, Google BigQuery)
-- Protokol v1.0 (kilitli) analiz betigi. OSF kaydina bu dosya oldugu gibi eklenir.
-- Tanimlayici kohort: sirozlu YB hastalarinda IV ilac tasiyicilarindan gelen
-- elektrolitsiz su esdegeri (EFW140) ve Na/Cl yuku, eczane kaydiyla desteklenen
-- bilesim ve deterministik senaryo sinirlari ile.
-- Hipotez testi, p-degeri, marj YOK. Yalnizca toplu sayilar doner.
--
-- Cikti bolumleri
--  F1  akis sayilari (Sekil 1)
--  T1  klinik ozellikler (kayitli kohort, kayit yok grubu, Na siniflari)
--  T2  hacim siniflari ve ilac bazinda bilesim kapsami
--  T3  EFW140 ve yukler: K, [L, H], dagilim; tum varyantlar ve populasyonlar
--  T3B bootstrap (5000 tekrar, seed 20261203): ortalama L, H icin dis zarf; K icin %95 GA
--  T4  YB etiketi x eczane bilesimi uyumsuzlugu; ilac ve yil bandi kirilimi; eMAR alt kumesi
--
-- Bilesim sozlugu v1.0 (protokol Ek A):
--   D5W (0 mmol/L Na), NACL09 (154/154), NACL083 (142/142), NACL045 (77/77),
--   METRO_PREMIKS (Na 140, Cl 135), BELIRSIZ (diger her sey)
-- EFW140 = V x (1 - Na/140); K = 0 (sozlukteki urunlerde potasyum yok)
-- Belirsiz hacim U icin: net [K - 0.1U, K + U]; pozitif [K, K + U]; negatif buyukluk [K, K + 0.1U];
--   Na ve Cl yuku [K, K + 0.154U]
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

-- ------------------------------------------------------------------ 7. bootstrap agirliklari (Poisson, seed 20261203)
CREATE TEMP TABLE bw AS
SELECT b, stay_id,
  CASE WHEN u < 0.367879 THEN 0 WHEN u < 0.735759 THEN 1 WHEN u < 0.919699 THEN 2 WHEN u < 0.981012 THEN 3
       WHEN u < 0.996340 THEN 4 WHEN u < 0.999406 THEN 5 WHEN u < 0.999917 THEN 6 ELSE 7 END AS w
FROM (
  SELECT b, stay_id,
    MOD(ABS(FARM_FINGERPRINT(CONCAT('20261203-', CAST(b AS STRING), '-', CAST(stay_id AS STRING)))), 1000000000) / 1000000000 AS u
  FROM (SELECT DISTINCT stay_id FROM hm WHERE kayit = 1)
  CROSS JOIN UNNEST(GENERATE_ARRAY(1, 5000)) AS b
);

-- ------------------------------------------------------------------ 8. bootstrap ortalamalari
CREATE TEMP TABLE bm AS
SELECT bw.b, g AS grup, h.olcu,
  SAFE_DIVIDE(SUM(bw.w * h.K), SUM(bw.w)) AS mK,
  SAFE_DIVIDE(SUM(bw.w * h.L), SUM(bw.w)) AS mL,
  SAFE_DIVIDE(SUM(bw.w * h.H), SUM(bw.w)) AS mH
FROM hm h
JOIN bw ON bw.stay_id = h.stay_id
CROSS JOIN UNNEST(['tum', h.na_grup]) AS g
WHERE h.kayit = 1 AND h.varyant = 'P_24s_tol2'
GROUP BY bw.b, g, h.olcu;

-- ------------------------------------------------------------------ 9. cikti
WITH
pop AS (
  -- birincil: kayitli; S2: kayit yok hastalar sifir yukle; S5: CRRT alanlar haric
  SELECT 'P_kayitli' AS populasyon, h.* FROM hm h WHERE kayit = 1
  UNION ALL SELECT 'S2_kayit_yok_sifir', h.* FROM hm h WHERE varyant = 'P_24s_tol2'
  UNION ALL SELECT 'S5_CRRT_haric', h.* FROM hm h WHERE kayit = 1 AND crrt = 0 AND varyant = 'P_24s_tol2'
),
t1_uzun AS (
  SELECT g AS grup, degisken, deger
  FROM (
    SELECT kn.*, p.kayit,
      CAST(yas AS FLOAT64) AS a01_yas,
      IF(gender = 'M', 1.0, 0.0) AS a02_erkek,
      IF(REGEXP_CONTAINS(admission_type, r'EMER|URGENT'), 1.0, 0.0) AS a03_acil_yatis,
      IF(first_careunit = 'Medical Intensive Care Unit (MICU)', 1.0, 0.0) AS a04_MICU,
      IF(first_careunit LIKE '%MICU/SICU%', 1.0, 0.0) AS a05_MICU_SICU,
      IF(first_careunit IN ('Surgical Intensive Care Unit (SICU)', 'Trauma SICU (TSICU)'), 1.0, 0.0) AS a06_SICU_TSICU,
      IF(REGEXP_CONTAINS(first_careunit, r'CVICU|CCU'), 1.0, 0.0) AS a07_CVICU_CCU,
      CAST(kreat0 AS FLOAT64) AS a10_kreatinin, CAST(bili0 AS FLOAT64) AS a11_bilirubin, CAST(inr0 AS FLOAT64) AS a12_INR,
      IF(na0 IS NOT NULL, 1.0, 0.0) AS a20_Na_olculmus, CAST(na0 AS FLOAT64) AS a21_Na0,
      CAST(na0_saat_once AS FLOAT64) AS a22_Na0_saat_once, CAST(glu0 AS FLOAT64) AS a23_glukoz0,
      DATETIME_DIFF(LEAST(outtime, DATETIME_ADD(intime, INTERVAL 24 HOUR)), intime, MINUTE) / 60 AS a30_gozlem_0_24_saat,
      IF(deathtime IS NOT NULL AND deathtime <= DATETIME_ADD(intime, INTERVAL 24 HOUR), 1.0, 0.0) AS a31_olum_24s,
      IF(outtime <= DATETIME_ADD(intime, INTERVAL 24 HOUR)
         AND NOT (deathtime IS NOT NULL AND deathtime <= DATETIME_ADD(intime, INTERVAL 24 HOUR)), 1.0, 0.0) AS a32_YB_cikis_24s_sag
    FROM kn
    JOIN (SELECT DISTINCT stay_id, kayit FROM hm) p ON kn.stay_id = p.stay_id
  )
  UNPIVOT (deger FOR degisken IN (a01_yas, a02_erkek, a03_acil_yatis, a04_MICU, a05_MICU_SICU, a06_SICU_TSICU, a07_CVICU_CCU,
    a10_kreatinin, a11_bilirubin, a12_INR, a20_Na_olculmus, a21_Na0, a22_Na0_saat_once, a23_glukoz0,
    a30_gozlem_0_24_saat, a31_olum_24s, a32_YB_cikis_24s_sag))
  CROSS JOIN UNNEST([IF(kayit = 1, 'kayitli_tum', 'kayit_yok'), IF(kayit = 1, CONCAT('kayitli_', na_grup), NULL)]) AS g
  WHERE g IS NOT NULL
),
ilac_top AS (
  SELECT IFNULL(ilac, '(ana ilac yok)') AS ilac FROM eo WHERE sinif = 'AB_sulu'
  GROUP BY 1 ORDER BY SUM(ml24) DESC LIMIT 30
),
sonuc AS (
  -- F1 akis
  SELECT 'F1_akis' AS bolum, 'hasta' AS k1, kat AS k2, '' AS k3, COUNT(*) AS n,
    CAST(NULL AS FLOAT64) AS v1, CAST(NULL AS FLOAT64) AS v2, CAST(NULL AS FLOAT64) AS v3, CAST(NULL AS FLOAT64) AS v4,
    CAST(NULL AS FLOAT64) AS v5, CAST(NULL AS FLOAT64) AS v6, CAST(NULL AS FLOAT64) AS v7, CAST(NULL AS FLOAT64) AS v8, '' AS ek
  FROM (SELECT stay_id, CASE WHEN kayit = 0 THEN '1_kayit_yok' WHEN vol = 0 THEN '2_kayitli_cozucusuz' ELSE '3_kayitli_cozuculu' END AS kat
        FROM hm WHERE varyant = 'P_24s_tol2' AND olcu = '4_toplam_sulu_hacim_ml')
  GROUP BY kat
  UNION ALL
  SELECT 'F1_akis', 'order_0_24s', kat, '', COUNT(*),
    SUM(ml24) / 1000, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'v1 = litre'
  FROM (SELECT ml24, CONCAT(sinif, ' | ', IF(sinif = 'AB_sulu', durum2, '-')) AS kat FROM eo WHERE ml24 > 0)
  GROUP BY kat

  -- T1 klinik ozellikler
  UNION ALL
  SELECT 'T1_klinik', grup, degisken, '', COUNT(*), AVG(deger), STDDEV_SAMP(deger),
    APPROX_QUANTILES(deger, 4)[OFFSET(2)], APPROX_QUANTILES(deger, 4)[OFFSET(1)], APPROX_QUANTILES(deger, 4)[OFFSET(3)],
    NULL, NULL, NULL, 'v1 ort, v2 SD, v3 medyan, v4 Q1, v5 Q3'
  FROM t1_uzun GROUP BY grup, degisken

  -- T2 sinif ve ilac bazinda bilesim kapsami (0-24 s)
  UNION ALL
  SELECT 'T2_sinif', sinif, '', '', COUNTIF(ml24 > 0), SUM(ml24) / 1000, SUM(ml72) / 1000,
    SAFE_DIVIDE(SUM(IF(c2 != 'BELIRSIZ', ml24, 0)), SUM(ml24)),
    SAFE_DIVIDE(COUNTIF(c2 != 'BELIRSIZ' AND ml24 > 0), COUNTIF(ml24 > 0)),
    NULL, NULL, NULL, NULL, 'n order 0-24 s; v1 L 0-24; v2 L 0-72; v3 belirli hacim payi; v4 belirli order payi'
  FROM eo GROUP BY sinif
  UNION ALL
  SELECT 'T2_ilac', t.ilac, '', '', COUNTIF(e.ml24 > 0), SUM(e.ml24) / 1000,
    SAFE_DIVIDE(SUM(IF(e.c2 = 'D5W', e.ml24, 0)), SUM(e.ml24)),
    SAFE_DIVIDE(SUM(IF(e.c2 IN ('NACL09', 'NACL083'), e.ml24, 0)), SUM(e.ml24)),
    SAFE_DIVIDE(SUM(IF(e.c2 IN ('NACL045', 'METRO_PREMIKS'), e.ml24, 0)), SUM(e.ml24)),
    SAFE_DIVIDE(SUM(IF(e.c2 = 'BELIRSIZ', e.ml24, 0)), SUM(e.ml24)),
    COUNT(DISTINCT IF(e.ml24 > 0, e.stay_id, NULL)), NULL, NULL,
    'AB_sulu; v1 L 0-24; v2 D5W payi; v3 NaCl payi; v4 diger belirli; v5 belirsiz; v6 farkli hasta'
  FROM eo e JOIN ilac_top t ON IFNULL(e.ilac, '(ana ilac yok)') = t.ilac
  WHERE e.sinif = 'AB_sulu'
  GROUP BY t.ilac

  -- T3 tanimlayici: K, L, H ozetleri
  UNION ALL
  SELECT 'T3_yuk', CONCAT(populasyon, ' | ', varyant), g, olcu, COUNT(*),
    AVG(K), AVG(L), AVG(H),
    APPROX_QUANTILES(L, 20)[OFFSET(10)], APPROX_QUANTILES(H, 20)[OFFSET(10)],
    APPROX_QUANTILES(L, 20)[OFFSET(18)], APPROX_QUANTILES(H, 20)[OFFSET(18)],
    COUNTIF(vol = 0) / COUNT(*),
    FORMAT('P95 L %.1f, P95 H %.1f | v1 ort K, v2 ort L, v3 ort H, v4 medyan L, v5 medyan H, v6 P90 L, v7 P90 H, v8 sulu tasiyici almayan payi',
      APPROX_QUANTILES(L, 100)[OFFSET(95)], APPROX_QUANTILES(H, 100)[OFFSET(95)])
  FROM pop
  CROSS JOIN UNNEST(['tum', na_grup]) AS g
  GROUP BY populasyon, varyant, g, olcu

  -- T3B bootstrap (birincil populasyon ve varyant)
  UNION ALL
  SELECT 'T3B_bootstrap', 'P_kayitli | P_24s_tol2', grup, olcu, COUNT(*),
    ARRAY_AGG(mL IGNORE NULLS ORDER BY mL)[SAFE_OFFSET(CAST(FLOOR(0.025 * COUNT(mL)) AS INT64))],
    ARRAY_AGG(mH IGNORE NULLS ORDER BY mH)[SAFE_OFFSET(CAST(CEIL(0.975 * COUNT(mH)) AS INT64) - 1)],
    ARRAY_AGG(mK IGNORE NULLS ORDER BY mK)[SAFE_OFFSET(CAST(FLOOR(0.025 * COUNT(mK)) AS INT64))],
    ARRAY_AGG(mK IGNORE NULLS ORDER BY mK)[SAFE_OFFSET(CAST(CEIL(0.975 * COUNT(mK)) AS INT64) - 1)],
    NULL, NULL, NULL, NULL,
    'n = tekrar; v1 ort L icin %2.5 (dis zarf alt); v2 ort H icin %97.5 (dis zarf ust); v3-v4 ort K %95 GA'
  FROM bm GROUP BY grup, olcu

  -- T4 YB etiketi x eczane bilesimi (AB_sulu, 0-24 s)
  UNION ALL
  SELECT 'T4_capraz', CONCAT('YB ', tasiyici), CONCAT('eczane ', c2), durum2, COUNT(*), SUM(ml24) / 1000,
    SUM(ml24) / SUM(SUM(ml24)) OVER (PARTITION BY tasiyici),
    COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY tasiyici),
    NULL, NULL, NULL, NULL, NULL, 'n order; v1 L; v2 satir ici hacim payi; v3 satir ici order payi'
  FROM eo WHERE sinif = 'AB_sulu' AND ml24 > 0
  GROUP BY tasiyici, c2, durum2
  UNION ALL
  SELECT 'T4_YB_D5W_ilac', t.ilac, '', '', COUNT(*), SUM(e.ml24) / 1000,
    SAFE_DIVIDE(SUM(IF(e.c2 = 'D5W', e.ml24, 0)), SUM(e.ml24)),
    SAFE_DIVIDE(SUM(IF(e.c2 IN ('NACL09', 'NACL083', 'NACL045', 'METRO_PREMIKS'), e.ml24, 0)), SUM(e.ml24)),
    SAFE_DIVIDE(SUM(IF(e.c2 = 'BELIRSIZ', e.ml24, 0)), SUM(e.ml24)),
    NULL, NULL, NULL, NULL, 'YB etiketi D5W olan orderlar; v1 L; v2 eczane D5W; v3 eczane tuzlu; v4 belirsiz'
  FROM eo e JOIN ilac_top t ON IFNULL(e.ilac, '(ana ilac yok)') = t.ilac
  WHERE e.sinif = 'AB_sulu' AND e.ml24 > 0 AND e.c_mv = 'D5W'
  GROUP BY t.ilac
  UNION ALL
  SELECT 'T4_bant', bant, '', '', COUNT(*), SUM(ml24) / 1000,
    SAFE_DIVIDE(SUM(IF(c_mv = c2, ml24, 0)), SUM(IF(c2 != 'BELIRSIZ' AND c_mv != 'BELIRSIZ', ml24, 0))),
    SAFE_DIVIDE(SUM(IF(c2 = 'BELIRSIZ', ml24, 0)), SUM(ml24)),
    NULL, NULL, NULL, NULL, NULL, 'v1 L; v2 iki kaynakta da belirli hacimde uyum payi; v3 eczanede belirsiz payi'
  FROM eo WHERE sinif = 'AB_sulu' AND ml24 > 0 GROUP BY bant
  UNION ALL
  SELECT 'T4_eMAR', CONCAT('YB ', c_mv), CONCAT('eczane ', c2), emar, COUNT(*),
    SUM(ml24) / 1000, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'v1 L; eMAR = ayni ilac icin +-2 s icinde uygulama kaydi'
  FROM (SELECT e.c_mv, e.c2, e.ml24, IF(m.orderid IS NULL, 'eMAR_yok', 'eMAR_var') AS emar
        FROM eo e LEFT JOIN emo m ON e.stay_id = m.stay_id AND e.orderid = m.orderid
        WHERE e.sinif = 'AB_sulu' AND e.ml24 > 0)
  GROUP BY c_mv, c2, emar
)
SELECT bolum, k1, k2, k3, n,
  ROUND(v1, 4) AS v1, ROUND(v2, 4) AS v2, ROUND(v3, 4) AS v3, ROUND(v4, 4) AS v4,
  ROUND(v5, 4) AS v5, ROUND(v6, 4) AS v6, ROUND(v7, 4) AS v7, ROUND(v8, 4) AS v8, ek
FROM sonuc
ORDER BY bolum, k1, k2, k3;
