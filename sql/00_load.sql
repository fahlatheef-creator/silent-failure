-- ============================================================================
-- 00_load.sql  -  Load raw files and define the monitored sets.
--
-- Two files in, matching the real IBM "Transactions for AML" layout:
--   trans    : the transaction ledger
--   accounts : account reference data (deliberately incomplete in the sample)
--
-- The point of this file is the split between what SHOULD be monitored and what
-- a buggy pipeline actually monitors. Every rule reads one of these two sets.
-- ============================================================================

-- Raw transactions, column names normalised from the IBM headers.
CREATE OR REPLACE TABLE txn AS
SELECT
    row_number() OVER ()                       AS txn_id,
    CAST("Timestamp" AS TIMESTAMP)             AS ts,
    "From Account"                             AS from_acct,
    "To Account"                               AS to_acct,
    CAST("Amount Paid" AS DOUBLE)              AS amount,
    "Payment Currency"                         AS currency,
    NULLIF("Payment Format", '')               AS payment_format,  -- empty string -> NULL
    CAST("Is Laundering" AS INTEGER)           AS is_laundering
FROM read_csv_auto('data/sample_trans.csv', header = true);

-- Account reference data. In the sample this is missing the fan-in hub.
CREATE OR REPLACE TABLE accounts AS
SELECT "Account" AS acct, "Bank" AS bank
FROM read_csv_auto('data/sample_accounts.csv', header = true);

-- The date window the programme is supposed to cover: the whole span.
-- Stored as parameters so the boundary is explicit and auditable.
CREATE OR REPLACE TABLE window_bounds AS
SELECT
    CAST(MIN(ts) AS DATE)              AS first_day,
    CAST(MAX(ts) AS DATE)             AS last_day
FROM txn;

-- CORRECT monitored set: every transaction in the window, inclusive of the last day.
CREATE OR REPLACE VIEW monitored_correct AS
SELECT t.*
FROM txn t, window_bounds w
WHERE CAST(t.ts AS DATE) >= w.first_day
  AND CAST(t.ts AS DATE) <= w.last_day;        -- '<=' keeps the final day

-- BUGGY monitored set: '< last_day' silently drops every transaction on the
-- final day. This is the classic off-by-one date-boundary error. It is upstream
-- of every buggy rule, so it looks like a detection failure, not a data problem.
CREATE OR REPLACE VIEW monitored_buggy AS
SELECT t.*
FROM txn t, window_bounds w
WHERE CAST(t.ts AS DATE) >= w.first_day
  AND CAST(t.ts AS DATE) <  w.last_day;         -- BUG D: '<' drops the last day
