-- ============================================================================
-- 01_rules.sql  -  The three monitoring rules, written correctly.
--
-- Every rule reads from a view called `monitored`. run.py points `monitored` at
-- either the full ledger (clean) or the date-truncated one (broken) before it
-- loads this file, so the same rule code runs over whichever coverage is active.
-- That is what lets the mutation mode inject one bug at a time.
--
-- Thresholds:
--   Mule    : inflow >= 1000 and 0.90 <= outflow/inflow <= 1.10
--   Fan-in  : >= 5 distinct senders into one account
--   Fan-out : >= 5 distinct recipients from one account
-- ============================================================================

-- Rule 1: mule pass-through. Money in, nearly all of it straight back out.
CREATE OR REPLACE VIEW rule_mule AS
WITH flows AS (
    SELECT acct,
           SUM(amount) FILTER (WHERE direction = 'in')  AS inflow,
           SUM(amount) FILTER (WHERE direction = 'out') AS outflow
    FROM (
        SELECT to_acct   AS acct, amount, 'in'  AS direction FROM monitored
        UNION ALL
        SELECT from_acct AS acct, amount, 'out' AS direction FROM monitored
    )
    GROUP BY acct
)
SELECT acct AS account, inflow, outflow,
       ROUND(outflow / inflow, 2) AS passthrough_ratio
FROM flows
WHERE inflow >= 1000
  AND outflow / inflow BETWEEN 0.90 AND 1.10;

-- Rule 2: fan-in. One account receiving from many distinct senders.
CREATE OR REPLACE VIEW rule_fanin AS
SELECT to_acct AS account, COUNT(DISTINCT from_acct) AS distinct_senders
FROM monitored
GROUP BY to_acct
HAVING COUNT(DISTINCT from_acct) >= 5;

-- The set of accounts the fan-in rule actually considers. The join-loss test
-- compares this to the full account universe. Correct version: every account.
CREATE OR REPLACE VIEW rule_fanin_candidates AS
SELECT DISTINCT to_acct AS account FROM monitored;

-- Rule 3: fan-out. One account paying out to many distinct recipients.
CREATE OR REPLACE VIEW rule_fanout AS
SELECT from_acct AS account, COUNT(DISTINCT to_acct) AS distinct_recipients
FROM monitored
GROUP BY from_acct
HAVING COUNT(DISTINCT to_acct) >= 5;
