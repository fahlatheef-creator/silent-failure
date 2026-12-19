# Silent Failure: testing whether an AML monitoring system sees everything

Most AML projects ask one question: can I detect laundering? This one asks a
different one. Can I prove the detection system is actually running on every
transaction it's supposed to?

That question comes from a real case. In November 2025 the Central Bank of
Ireland fined Coinbase Europe about 21.5 million euro. The rules themselves
weren't the problem. Three coding errors affecting five of 21 monitoring scenarios let
transactions through without full monitoring, including crypto addresses that contained
special characters like the ampersand. More than 30 million transactions
escaped proper monitoring before anyone caught it. The rules looked fine on the
screen. Nobody was testing whether they ran on all the data.

So this project builds three ordinary monitoring rules, plants four realistic
bugs, and writes the tests that catch the bugs. The tests are the point, not the
rules.

This is a self-directed project. The code was written with AI coding tools.

## How it's wired

Every rule reads from a view called `monitored`. Before it runs a rule, `run.py`
points `monitored` at either the full ledger or a date-truncated copy, and loads
either the correct rule or one buggy rule. Because each bug sits in its own file
and reads the same `monitored`, any one of the four bugs can be switched on by
itself. That is what makes the mutation mode below possible.

| File | What it does |
|------|--------------|
| `sql/00_load.sql` | Loads the data, builds `monitored_correct` and `monitored_buggy` |
| `sql/00_load_real.sql` | Same for the real IBM file (used with `--real`) |
| `sql/01_rules.sql` | The three rules, correct, reading `monitored` |
| `sql/02_bug_mule.sql` | Mule rule with the special-character bug |
| `sql/02_bug_fanin.sql` | Fan-in rule with the join-loss bug |
| `sql/02_bug_fanout.sql` | Fan-out rule with the null-filter bug |
| `sql/03_tests.sql` | Reconciliation, join-loss and canary tests |
| `sql/04_tuning.sql` | Threshold tuning for all three rules, with precision and recall |
| `run.py` | Runs the modes below |
| `data/generate_sample.py` | Builds a synthetic sample in the IBM schema |

## Running it

```bash
pip install duckdb
python run.py
```

That builds the sample, runs the clean system against the broken one, and prints
the tuning tables. The clean system passes every test, the broken system fails
six, each pointing at a bug.

```bash
python run.py --mutate 20
```

Mutation mode. Each trial starts from a fully correct system, injects one bug
picked at random from the four, and checks that the specific test meant to catch
that bug goes red, not just that some test failed. That distinction matters: a
suite that fails for the wrong reason isn't really catching the bug. Over twenty
trials every injected bug is caught by its own test.

```bash
python run.py --real path/to/HI-Small_Trans.csv
```

Real mode. Download `HI-Small_Trans.csv` from the IBM Transactions for AML
dataset on Kaggle
(https://www.kaggle.com/datasets/ealtman2019/ibm-transactions-for-anti-money-laundering-aml)
and point the script at it. On real data it reports the date-boundary coverage
gap as a real transaction count and value, and runs the tuning tables on the
real labelled data. The four planted canaries don't apply to real data, so that
part is skipped.

## The three rules

Mule pass-through: money comes in and nearly all of it (90 to 110 percent) goes
straight back out.

Fan-in: one account taking money from a lot of different senders.

Fan-out: one account paying money out to a lot of different recipients.

## The four bugs, and what catches each one

| Bug | What it looks like in the code | What catches it |
|-----|--------------------------------|-----------------|
| A, special characters | `split_part(acct,'&',1)` mangles any account id with an ampersand, so its money scatters under the wrong key. Inspired by the Coinbase failure. | Canary `MULE&01` |
| B, join loss | an `INNER JOIN` onto an incomplete accounts file quietly drops any account not in the file | Join-loss test, canary `FANINHUB` |
| C, null filter | `payment_format <> 'Cash'` also drops rows with no format, because `NULL <> 'Cash'` is UNKNOWN rather than TRUE | Canary `FANOUTHUB` |
| D, date boundary | `ts < last_day` cuts off every transaction on the final day of the window | Reconciliation test, canary `MULELAST` |

The three kinds of test are the ones an assurance team would run against a live
system. Reconciliation: does the monitored set still hold every transaction and
every euro from the source ledger? Join-loss: does a rule quietly drop accounts
before it scores them? Canaries: known suspicious patterns planted in the data
that have to get flagged.

## Threshold tuning

`04_tuning.sql` sweeps a threshold for each of the three rules and reports, at
every setting: alerts, true positives, false positives, missed laundering,
precision and recall. `run.py` puts an illustrative euro cost on top, a cost per
false alert reviewed and a cost per laundering account missed, and names the
lowest-cost setting for each rule. The costs are placeholders you can change, but
they turn the usual "more alerts versus more misses" argument into one number a
non-technical reviewer can read at a glance. The mule sweep moves the pass-through
band, the fan-in and fan-out sweeps move the counterparty count.

Precision and recall here are account-level, not transaction-level: an account
counts as laundering if any of its transactions is labelled laundering, and the
rules flag accounts, so the metrics are measured the same way.

## A few honest notes

The sample data is synthetic (the generator in `data/`) and the laundering
patterns and the bugs are both planted by hand. This is a project about testing
controls, not a claim that I caught real laundering. Say that plainly. To get
numbers on a real ledger, run `--real` against the IBM Kaggle file.

On the real file, the join-loss bug has no separate accounts file to trip over,
so that control is demonstrated on the sample where the accounts file is
deliberately missing a hub. The date-boundary and tuning numbers are real on
real data.

The rules are kept simple on purpose, so every number can be traced back line by
line.

## What it covers

SQL: CTEs, aggregation with FILTER, joins, the three-valued
logic that trips most people up, and precision/recall computed in SQL.

AML: mule pass-through, fan-in, fan-out, threshold calibration, and the
false-positive versus coverage trade-off priced in euros.

Control testing: reconciliation and join-loss checks, canaries, and a mutation
mode that injects a random bug and proves the suite catches it. That last part is
the audit habit applied to code, and it's the part most monitoring teams skip.
