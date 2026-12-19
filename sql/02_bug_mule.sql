-- ============================================================================
-- 02_bug_mule.sql  -  Mule rule with the special-character bug (BUG A).
--
-- split_part(acct,'&',1) was meant to "clean" account ids. For "MULE&01" it
-- returns "MULE", so that account's inflow and outflow land under a wrong key
-- and the pass-through pattern never assembles. Inspired by the Coinbase Europe
-- case, where wallet addresses containing special characters escaped five of 21
-- scenarios; the mechanism here is a stand-in, not a reproduction of their code.
--
-- Overrides the canonical rule_mule view. Reads the same `monitored` as the
-- correct version, so this isolates the special-character bug and nothing else.
-- ============================================================================

CREATE OR REPLACE VIEW rule_mule AS
WITH flows AS (
    SELECT acct,
           SUM(amount) FILTER (WHERE direction = 'in')  AS inflow,
           SUM(amount) FILTER (WHERE direction = 'out') AS outflow
    FROM (
        SELECT split_part(to_acct,   '&', 1) AS acct, amount, 'in'  AS direction FROM monitored
        UNION ALL
        SELECT split_part(from_acct, '&', 1) AS acct, amount, 'out' AS direction FROM monitored
    )
    GROUP BY acct
)
SELECT acct AS account, inflow, outflow,
       ROUND(outflow / inflow, 2) AS passthrough_ratio
FROM flows
WHERE inflow >= 1000
  AND outflow / inflow BETWEEN 0.90 AND 1.10;
