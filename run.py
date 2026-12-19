"""
Silent Failure - run the monitoring pipeline and prove the control tests catch
the bugs.

    python run.py                  # clean vs broken, then threshold tuning
    python run.py --mutate 20      # inject one random bug per trial, prove it's caught
    python run.py --real FILE.csv  # real IBM data: reconciliation + tuning on real volume

How it is wired: every rule reads a view called `monitored`. run.py points that
at the full ledger or the date-truncated one, and loads either the correct rule
or a single buggy rule, so any one of the four bugs can be switched on alone.

Exit code is 0 only when the clean system passes every test and the broken system
is caught (or, in --mutate, when every injected bug is caught).
"""

import argparse
import os
import random
import sys

try:
    import duckdb
except ImportError:
    sys.exit("duckdb is not installed. Run:  pip install duckdb")

HERE = os.path.dirname(os.path.abspath(__file__))
SQL = os.path.join(HERE, "sql")
OUT = os.path.join(HERE, "output")

# Illustrative euro costs for the tuning trade-off. Not real ASML/Coinbase
# figures: a placeholder for "an analyst reviews a false alert" versus "a
# laundering account slips through". Change them and the best threshold moves.
COST_FP = 40       # cost of reviewing one false alert
COST_FN = 1000     # cost of one missed laundering account

# bug -> (human label, the test that should go red)
# Each bug maps to (label, the test that should catch it, a checker that confirms
# THAT specific test went red). The checker is what makes mutation mode honest: a
# trial only counts as caught when the test meant for the injected bug fires, not
# when any test happens to fail.
BUGS = {
    "mule":   ("special-character bug in the mule rule", "canary MULE&01",
               lambda r: not r["canary"]["MULE&01"]),
    "fanin":  ("join-loss bug in the fan-in rule", "join-loss test and canary FANINHUB",
               lambda r: (not r["joinl_pass"]) and (not r["canary"]["FANINHUB"])),
    "fanout": ("null-filter bug in the fan-out rule", "canary FANOUTHUB",
               lambda r: not r["canary"]["FANOUTHUB"]),
    "date":   ("date-boundary bug in the monitored coverage", "reconciliation and canary MULELAST",
               lambda r: (not r["recon_pass"]) and (not r["canary"]["MULELAST"])),
}


def read_sql(name):
    with open(os.path.join(SQL, name)) as f:
        return f.read()


def set_monitored(con, which):
    con.execute(f"CREATE OR REPLACE VIEW monitored AS SELECT * FROM monitored_{which}")


def build_pipeline(con, monitored="correct", bugs=()):
    """Point `monitored` at the chosen coverage, start from the correct rules,
    then overlay each named rule bug. 'date' is the coverage bug and is applied
    by choosing the truncated monitored set, so it is not a rule file."""
    set_monitored(con, "buggy" if "date" in bugs else monitored)
    con.execute(read_sql("01_rules.sql"))
    for b in bugs:
        if b in ("mule", "fanin", "fanout"):
            con.execute(read_sql(f"02_bug_{b}.sql"))
    con.execute(read_sql("03_tests.sql"))


def run_tests(con):
    recon = con.execute("SELECT * FROM test_reconciliation").fetchone()
    joinl = con.execute("SELECT * FROM test_join_loss").fetchone()
    canaries = con.execute("SELECT account, rule, note, flagged FROM test_canaries").fetchall()
    failures = []
    if not recon[4]:
        failures.append(f"reconciliation ({recon[2]:,} txns / {recon[3]:,.0f} missing)")
    if not joinl[3]:
        failures.append(f"join-loss ({joinl[2]} accounts dropped)")
    for acct, rule, note, flagged in canaries:
        if not flagged:
            failures.append(f"canary {acct} missed by {rule}")
    return {
        "recon": recon, "joinl": joinl, "canaries": canaries, "failures": failures,
        "recon_pass": bool(recon[4]),
        "joinl_pass": bool(joinl[3]),
        "canary": {acct: bool(flagged) for acct, rule, note, flagged in canaries},
    }


def print_tuning(con, title, view, knob_label):
    rows = con.execute(f"SELECT * FROM {view}").fetchall()
    print(f"\n{title}")
    print(f"   {knob_label:<12}{'alerts':<8}{'true+':<7}{'false+':<8}{'missed':<8}"
          f"{'prec':<7}{'recall':<8}{'cost (EUR)'}")
    best_t, best_cost = None, None
    for row in rows:
        knob, alerts, tp, fp, missed, prec, recall = row
        cost = fp * COST_FP + missed * COST_FN
        if best_cost is None or cost < best_cost:
            best_cost, best_t = cost, knob
        prec_s = "n/a" if prec is None else f"{prec:.2f}"
        rec_s = "n/a" if recall is None else f"{recall:.2f}"
        knob_s = f"{knob:.2f}" if isinstance(knob, float) else str(knob)
        print(f"   {knob_s:<12}{alerts:<8}{tp:<7}{fp:<8}{missed:<8}{prec_s:<7}{rec_s:<8}{cost:>10,.0f}")
    bt = f"{best_t:.2f}" if isinstance(best_t, float) else str(best_t)
    print(f"   lowest-cost setting: {bt}  (EUR {best_cost:,.0f} at "
          f"EUR {COST_FP}/false alert, EUR {COST_FN}/missed account)")


def ensure_sample():
    if not os.path.exists(os.path.join(HERE, "data", "sample_trans.csv")):
        print("Sample not found, generating it.")
        import subprocess
        subprocess.run([sys.executable, os.path.join("data", "generate_sample.py")], check=True)


# ---- the three modes --------------------------------------------------------

def mode_default(con):
    print("Loading synthetic sample.")
    ensure_sample()
    con.execute(read_sql("00_load.sql"))
    con.execute(read_sql("04_tuning.sql"))
    txns = con.execute("SELECT COUNT(*) FROM txn").fetchone()[0]
    print(f"Loaded {txns:,} transactions.")

    build_pipeline(con, monitored="correct", bugs=())
    clean = run_tests(con)
    build_pipeline(con, monitored="buggy", bugs=("mule", "fanin", "fanout", "date"))
    broken = run_tests(con)

    print("\n" + "=" * 68)
    print("CLEAN SYSTEM vs FULLY BROKEN SYSTEM")
    print("=" * 68)
    print(f"  clean system  : {'all tests pass' if not clean['failures'] else 'FAILURES: ' + ', '.join(clean['failures'])}")
    print(f"  broken system : {len(broken['failures'])} tests fail, each pointing to a bug:")
    for fail in broken["failures"]:
        print(f"      - {fail}")

    print_tuning(con, "THRESHOLD TUNING - mule pass-through band", "tuning_mule", "band x")
    print_tuning(con, "THRESHOLD TUNING - fan-in", "tuning_fanin", "min senders")
    print_tuning(con, "THRESHOLD TUNING - fan-out", "tuning_fanout", "min recips")

    ok = (not clean["failures"]) and len(broken["failures"]) >= 4
    print("\n" + "=" * 68)
    print(f"VERDICT: clean passes = {not clean['failures']}, "
          f"broken caught {len(broken['failures'])} failures")
    print("=" * 68)
    return ok


def mode_mutate(con, trials):
    print("Loading synthetic sample.")
    ensure_sample()
    con.execute(read_sql("00_load.sql"))
    print(f"Mutation testing: {trials} trials, one random bug each.\n")
    all_caught = True
    for i in range(1, trials + 1):
        bug = random.choice(list(BUGS))
        build_pipeline(con, monitored="correct", bugs=(bug,))
        res = run_tests(con)
        label, expected, check = BUGS[bug]
        caught = check(res)                      # did the RIGHT test fire?
        all_caught = all_caught and caught
        mark = "caught by its own test" if caught else "MISSED by its test"
        fired = "; ".join(res["failures"]) if res["failures"] else "nothing fired"
        print(f"  trial {i:>2}: injected {label:<42} -> {mark}")
        print(f"            expected: {expected}; fired: {fired}")
    print(f"\nEvery injected bug caught by the test meant for it: {'yes' if all_caught else 'NO'}")
    return all_caught


def mode_real(con, path):
    if not os.path.exists(path):
        sys.exit(f"file not found: {path}")
    print(f"Loading real IBM data: {path}")
    con.execute(read_sql("00_load_real.sql").replace("{TRANS_PATH}", path))
    con.execute(read_sql("04_tuning.sql"))
    txns = con.execute("SELECT COUNT(*) FROM txn").fetchone()[0]
    print(f"Loaded {txns:,} transactions.\n")

    # Reconciliation of the date-boundary coverage gap on real volume.
    set_monitored(con, "buggy")
    con.execute(read_sql("01_rules.sql"))
    con.execute(read_sql("03_tests.sql"))
    recon = con.execute("SELECT * FROM test_reconciliation").fetchone()
    print("=" * 68)
    print("COVERAGE RECONCILIATION on real data (date-boundary bug active)")
    print("=" * 68)
    print(f"  source transactions : {recon[0]:,}")
    print(f"  monitored (buggy)   : {recon[1]:,}")
    print(f"  escaped monitoring  : {recon[2]:,} transactions, EUR {recon[3]:,.0f}")

    print_tuning(con, "THRESHOLD TUNING on real data - mule band", "tuning_mule", "band x")
    print_tuning(con, "THRESHOLD TUNING on real data - fan-in", "tuning_fanin", "min senders")
    print_tuning(con, "THRESHOLD TUNING on real data - fan-out", "tuning_fanout", "min recips")
    print("\nNote: the four planted canaries do not apply to real data, so this mode")
    print("reports real reconciliation and real precision/recall/cost instead.")
    return True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--real", metavar="CSV", help="path to the real IBM transactions CSV")
    ap.add_argument("--mutate", type=int, nargs="?", const=20, metavar="N",
                    help="inject one random bug per trial (default 20) and prove it is caught")
    args = ap.parse_args()

    os.chdir(HERE)
    os.makedirs(OUT, exist_ok=True)
    con = duckdb.connect()

    if args.real:
        ok = mode_real(con, args.real)
    elif args.mutate is not None:
        ok = mode_mutate(con, args.mutate)
    else:
        ok = mode_default(con)

    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
