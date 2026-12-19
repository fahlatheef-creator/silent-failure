-- ============================================================================
-- 02_bug_fanout.sql  -  Fan-out rule with the null-filter bug (BUG C).
--
-- 'payment_format <> Cash' reads like "everything except cash". But NULL <> 'Cash'
-- is UNKNOWN in SQL, not TRUE, so rows with a missing format are dropped as well.
-- A hub that pays out only on NULL-format rows disappears. Overrides rule_fanout,
-- reads the same `monitored`, so it isolates the null-filter bug.
-- ============================================================================

CREATE OR REPLACE VIEW rule_fanout AS
SELECT from_acct AS account, COUNT(DISTINCT to_acct) AS distinct_recipients
FROM monitored
WHERE payment_format <> 'Cash'                   -- also drops NULL formats
GROUP BY from_acct
HAVING COUNT(DISTINCT to_acct) >= 5;
