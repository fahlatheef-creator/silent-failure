-- ============================================================================
-- 00_load_real.sql  -  Load the real IBM HI-Small file instead of the sample.
--
-- Use with:  python run.py --real path/to/HI-Small_Trans.csv
--
-- The IBM transaction file names the two account columns "Account" (sender) and
-- "Account.1" (receiver). This loads them into the same `txn` shape everything
-- else uses, so rules and tests are unchanged.
--
-- The IBM download has no separate accounts file, so `accounts` is derived from
-- the ledger itself and is therefore complete. That means the join-loss bug
-- (BUG B) shows PASS on real data - there is no incomplete reference file for it
-- to trip over. The special-character, null-format and date-boundary bugs all
-- still bite. The join-loss control is demonstrated on the sample, where the
-- accounts file is deliberately missing a hub. Explain that distinction rather
-- than hiding it.
--
-- {TRANS_PATH} is substituted by run.py.
-- ============================================================================

CREATE OR REPLACE TABLE txn AS
SELECT
    row_number() OVER ()                       AS txn_id,
    CAST("Timestamp" AS TIMESTAMP)             AS ts,
    "Account"                                  AS from_acct,
    "Account.1"                                AS to_acct,
    CAST("Amount Paid" AS DOUBLE)              AS amount,
    "Payment Currency"                         AS currency,
    NULLIF("Payment Format", '')               AS payment_format,
    CAST("Is Laundering" AS INTEGER)           AS is_laundering
FROM read_csv_auto('{TRANS_PATH}', header = true);

-- Accounts derived from the ledger (complete by construction - see header note).
CREATE OR REPLACE TABLE accounts AS
SELECT DISTINCT acct, '001' AS bank
FROM (SELECT from_acct AS acct FROM txn UNION SELECT to_acct FROM txn);

CREATE OR REPLACE TABLE window_bounds AS
SELECT CAST(MIN(ts) AS DATE) AS first_day, CAST(MAX(ts) AS DATE) AS last_day FROM txn;

CREATE OR REPLACE VIEW monitored_correct AS
SELECT t.* FROM txn t, window_bounds w
WHERE CAST(t.ts AS DATE) >= w.first_day AND CAST(t.ts AS DATE) <= w.last_day;

CREATE OR REPLACE VIEW monitored_buggy AS
SELECT t.* FROM txn t, window_bounds w
WHERE CAST(t.ts AS DATE) >= w.first_day AND CAST(t.ts AS DATE) <  w.last_day;  -- BUG D
