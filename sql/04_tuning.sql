-- ============================================================================
-- 04_tuning.sql  -  Threshold tuning for all three rules.
--
-- Tuning is done on monitored_correct, the clean, complete ledger: you calibrate
-- thresholds on good data, not on a system you already know is dropping rows.
--
-- Each view reports, per candidate threshold:
--   alerts      accounts the rule would flag
--   true_pos    of those, how many touch a labelled laundering transaction
--   false_pos   alerts that don't
--   missed      labelled laundering accounts the threshold does NOT flag
--   precision   true_pos / alerts          (higher = less noise)
--   recall      true_pos / all laundering  (higher = less missed)
--
-- run.py adds a euro cost per false alert and per missed account on top of these.
-- ============================================================================

-- ---- Fan-out: sweep the distinct-recipient cut-off ---------------------------
CREATE OR REPLACE VIEW tuning_fanout AS
WITH degree AS (
    SELECT from_acct AS account,
           COUNT(DISTINCT to_acct) AS deg,
           MAX(is_laundering)      AS laund
    FROM monitored_correct
    GROUP BY from_acct
),
tot AS (SELECT SUM(laund) AS n FROM degree),
th(t) AS (VALUES (3), (4), (5), (6), (7), (8))
SELECT t AS threshold,
       COUNT(*) FILTER (WHERE deg >= t)                   AS alerts,
       COUNT(*) FILTER (WHERE deg >= t AND laund = 1)     AS true_pos,
       COUNT(*) FILTER (WHERE deg >= t AND laund = 0)     AS false_pos,
       (SELECT n FROM tot) - COUNT(*) FILTER (WHERE deg >= t AND laund = 1) AS missed,
       ROUND(COUNT(*) FILTER (WHERE deg >= t AND laund = 1)
             / NULLIF(COUNT(*) FILTER (WHERE deg >= t), 0)::DOUBLE, 3)      AS precision,
       ROUND(COUNT(*) FILTER (WHERE deg >= t AND laund = 1)
             / NULLIF((SELECT n FROM tot), 0)::DOUBLE, 3)                   AS recall
FROM degree, th
GROUP BY t ORDER BY t;

-- ---- Fan-in: sweep the distinct-sender cut-off ------------------------------
CREATE OR REPLACE VIEW tuning_fanin AS
WITH degree AS (
    SELECT to_acct AS account,
           COUNT(DISTINCT from_acct) AS deg,
           MAX(is_laundering)        AS laund
    FROM monitored_correct
    GROUP BY to_acct
),
tot AS (SELECT SUM(laund) AS n FROM degree),
th(t) AS (VALUES (3), (4), (5), (6), (7), (8))
SELECT t AS threshold,
       COUNT(*) FILTER (WHERE deg >= t)                   AS alerts,
       COUNT(*) FILTER (WHERE deg >= t AND laund = 1)     AS true_pos,
       COUNT(*) FILTER (WHERE deg >= t AND laund = 0)     AS false_pos,
       (SELECT n FROM tot) - COUNT(*) FILTER (WHERE deg >= t AND laund = 1) AS missed,
       ROUND(COUNT(*) FILTER (WHERE deg >= t AND laund = 1)
             / NULLIF(COUNT(*) FILTER (WHERE deg >= t), 0)::DOUBLE, 3)      AS precision,
       ROUND(COUNT(*) FILTER (WHERE deg >= t AND laund = 1)
             / NULLIF((SELECT n FROM tot), 0)::DOUBLE, 3)                   AS recall
FROM degree, th
GROUP BY t ORDER BY t;

-- ---- Mule: sweep the pass-through band -------------------------------------
-- The band is [x, 2-x] around 1.0, so x = 0.90 is the current 0.90 to 1.10.
-- Tighter band (higher x) = fewer, cleaner alerts but more missed.
CREATE OR REPLACE VIEW tuning_mule AS
WITH flows AS (
    SELECT acct,
           SUM(amount) FILTER (WHERE direction = 'in')  AS inflow,
           SUM(amount) FILTER (WHERE direction = 'out') AS outflow,
           MAX(laund)                                   AS laund
    FROM (
        SELECT to_acct   AS acct, amount, 'in'  AS direction, is_laundering AS laund FROM monitored_correct
        UNION ALL
        SELECT from_acct AS acct, amount, 'out' AS direction, is_laundering AS laund FROM monitored_correct
    )
    GROUP BY acct
),
cand AS (
    SELECT outflow / inflow AS ratio, laund
    FROM flows
    WHERE inflow >= 1000 AND inflow > 0
),
tot AS (SELECT SUM(laund) AS n FROM cand),
band(x) AS (VALUES (0.70), (0.80), (0.90), (0.95))
SELECT x AS passthrough_min,
       COUNT(*) FILTER (WHERE ratio BETWEEN x AND 2 - x)                 AS alerts,
       COUNT(*) FILTER (WHERE ratio BETWEEN x AND 2 - x AND laund = 1)   AS true_pos,
       COUNT(*) FILTER (WHERE ratio BETWEEN x AND 2 - x AND laund = 0)   AS false_pos,
       (SELECT n FROM tot) - COUNT(*) FILTER (WHERE ratio BETWEEN x AND 2 - x AND laund = 1) AS missed,
       ROUND(COUNT(*) FILTER (WHERE ratio BETWEEN x AND 2 - x AND laund = 1)
             / NULLIF(COUNT(*) FILTER (WHERE ratio BETWEEN x AND 2 - x), 0)::DOUBLE, 3)      AS precision,
       ROUND(COUNT(*) FILTER (WHERE ratio BETWEEN x AND 2 - x AND laund = 1)
             / NULLIF((SELECT n FROM tot), 0)::DOUBLE, 3)                                    AS recall
FROM cand, band
GROUP BY x ORDER BY x;
