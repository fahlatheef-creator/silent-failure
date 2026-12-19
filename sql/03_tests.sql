-- ============================================================================
-- 03_tests.sql  -  The control tests, run against whatever pipeline is active.
--
-- These read the canonical `monitored` view and the canonical rule_* views, so
-- they report on whichever system run.py has built: clean, fully broken, or a
-- single injected mutation. Each view exposes a `pass` boolean.
-- ============================================================================

-- Test 1: coverage reconciliation. Does the monitored set still hold every
-- transaction and every euro from the source ledger?
CREATE OR REPLACE VIEW test_reconciliation AS
WITH src AS (SELECT COUNT(*) c, SUM(amount) v FROM txn),
     mon AS (SELECT COUNT(*) c, SUM(amount) v FROM monitored)
SELECT src.c AS source_txns, mon.c AS monitored_txns,
       src.c - mon.c AS missing_txns,
       ROUND(src.v - mon.v, 2) AS missing_value,
       (src.c = mon.c) AS "pass"
FROM src, mon;

-- Test 2: join-loss. Does the fan-in rule drop any account before scoring it?
CREATE OR REPLACE VIEW test_join_loss AS
WITH universe AS (SELECT COUNT(DISTINCT to_acct) n FROM monitored),
     scored   AS (SELECT COUNT(*) n FROM rule_fanin_candidates)
SELECT universe.n AS universe_accounts,
       scored.n   AS accounts_scored,
       universe.n - scored.n AS accounts_dropped,
       (universe.n = scored.n) AS "pass"
FROM universe, scored;

-- Test 3: canaries. Each planted pattern must be flagged by its rule.
CREATE OR REPLACE VIEW test_canaries AS
WITH expected(account, rule, note) AS (
    VALUES
      ('MULE&01',   'mule',   'mule with & in id (special-character bug)'),
      ('MULELAST',  'mule',   'mule active only on the last day (date-boundary bug)'),
      ('FANINHUB',  'fanin',  'fan-in hub absent from accounts file (join-loss bug)'),
      ('FANOUTHUB', 'fanout', 'fan-out hub paying out on NULL formats (null-filter bug)')
),
hits AS (
    SELECT account, 'mule'   AS rule FROM rule_mule
    UNION ALL SELECT account, 'fanin'  FROM rule_fanin
    UNION ALL SELECT account, 'fanout' FROM rule_fanout
)
SELECT e.account, e.rule, e.note,
       (e.account IN (SELECT account FROM hits WHERE rule = e.rule)) AS flagged,
       (e.account IN (SELECT account FROM hits WHERE rule = e.rule)) AS "pass"
FROM expected e
ORDER BY e.rule, e.account;
