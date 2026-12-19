-- ============================================================================
-- 02_bug_fanin.sql  -  Fan-in rule with the join-loss bug (BUG B).
--
-- The INNER JOIN to the accounts file was added to "only score known accounts".
-- Any account missing from that file (here, the fan-in hub) is dropped before
-- the count, so its fan-in is never evaluated. Overrides rule_fanin and its
-- candidates view so the join-loss test sees the shortfall too.
-- ============================================================================

CREATE OR REPLACE VIEW rule_fanin AS
SELECT m.to_acct AS account, COUNT(DISTINCT m.from_acct) AS distinct_senders
FROM monitored m
INNER JOIN accounts a ON a.acct = m.to_acct      -- drops accounts not in the file
GROUP BY m.to_acct
HAVING COUNT(DISTINCT m.from_acct) >= 5;

CREATE OR REPLACE VIEW rule_fanin_candidates AS
SELECT DISTINCT m.to_acct AS account
FROM monitored m
INNER JOIN accounts a ON a.acct = m.to_acct;
