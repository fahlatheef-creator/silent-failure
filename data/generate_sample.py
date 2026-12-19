"""
Generate a synthetic sample in the IBM "Transactions for AML" schema so the
pipeline runs before you download the real HI-Small files.

Output (written next to this script):
  sample_trans.csv     - transactions, IBM column names
  sample_accounts.csv  - account reference data, deliberately MISSING one hub

The data is synthetic and the laundering canaries are planted by hand. Say so
in the README and in interviews - it is a control-testing project, not a claim
about real detections.

Run:  python data/generate_sample.py
"""

import csv
import os
import random
from datetime import datetime, timedelta

random.seed(42)

HERE = os.path.dirname(os.path.abspath(__file__))
TRANS_PATH = os.path.join(HERE, "sample_trans.csv")
ACCT_PATH = os.path.join(HERE, "sample_accounts.csv")

# Window: 2022-09-01 .. 2022-09-10 (10 days), matching HI-Small's span.
START = datetime(2022, 9, 1)
LAST_DAY = datetime(2022, 9, 10)          # the final day - date-boundary bug drops this
FORMATS = ["ACH", "Wire", "Cheque", "Credit Card"]

NORMAL_ACCTS = [f"ACC{n:03d}" for n in range(400)]

# Canary accounts. Each is built to trip exactly one rule, and each exposes one
# planted bug when the buggy version of that rule runs.
MULE_AMP = "MULE&01"     # mule, id contains '&'  -> special-character bug
MULE_LAST = "MULELAST"   # mule, active only on the last day -> date-boundary bug
FANIN_HUB = "FANINHUB"   # fan-in hub, absent from accounts file -> join-loss bug
FANOUT_HUB = "FANOUTHUB" # fan-out hub, all sends have NULL format -> null-filter bug

CANARIES = [MULE_AMP, MULE_LAST, FANIN_HUB, FANOUT_HUB]

rows = []  # each: [ts, from_bank, from_acct, to_bank, to_acct, amount, currency, fmt, is_laundering]


def rand_ts(day_offset=None):
    if day_offset is None:
        day_offset = random.randint(0, 9)
    base = START + timedelta(days=day_offset)
    return base + timedelta(minutes=random.randint(0, 24 * 60 - 1))


def add(ts, frm, to, amount, fmt, laundering):
    rows.append([
        ts.strftime("%Y/%m/%d %H:%M"),
        "001", frm, "001", to,
        f"{amount:.2f}", "EUR", fmt, laundering,
    ])


# ---- background noise: ordinary low-degree activity -------------------------
# Each normal account trades with only 1-3 fixed counterparties, so a normal
# account's distinct-recipient and distinct-sender counts stay low. That is what
# lets the fan-in / fan-out rules (and the threshold tuning) separate the hubs
# from ordinary traffic instead of flagging everyone.
edges = []
for a in NORMAL_ACCTS:
    k = random.randint(1, 3)
    for p in random.sample([x for x in NORMAL_ACCTS if x != a], k):
        edges.append((a, p))

for _ in range(3500):
    frm, to = random.choice(edges)
    add(rand_ts(), frm, to, random.uniform(20, 900), random.choice(FORMATS), 0)

# ---- Canary 1: mule with '&' in its id (not on the last day) ----------------
# Receives a lump sum, pushes ~100% straight back out.
add(rand_ts(2), "ACC010", MULE_AMP, 9000, "Wire", 1)
add(rand_ts(2), MULE_AMP, "ACC011", 4500, "Wire", 1)
add(rand_ts(2), MULE_AMP, "ACC012", 4400, "Wire", 1)

# ---- Canary 2: mule active only on the last day -----------------------------
add(rand_ts(9), "ACC020", MULE_LAST, 8000, "ACH", 1)
add(rand_ts(9), MULE_LAST, "ACC021", 4000, "ACH", 1)
add(rand_ts(9), MULE_LAST, "ACC022", 3900, "ACH", 1)

# ---- Canary 3: fan-in hub, absent from the accounts file --------------------
for i in range(8):
    add(rand_ts(4), f"ACC{100 + i:03d}", FANIN_HUB, random.uniform(500, 1500), "ACH", 1)

# ---- Canary 4: fan-out hub, every send has a NULL payment format -------------
add(rand_ts(5), "ACC200", FANOUT_HUB, 20000, "Wire", 1)       # inflow to fund it
for i in range(8):
    add(rand_ts(5), FANOUT_HUB, f"ACC{300 + i:03d}", random.uniform(1500, 2500), "", 1)  # "" -> NULL


def write():
    with open(TRANS_PATH, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow([
            "Timestamp", "From Bank", "From Account", "To Bank", "To Account",
            "Amount Paid", "Payment Currency", "Payment Format", "Is Laundering",
        ])
        w.writerows(rows)

    # Accounts file holds every account that appears EXCEPT the fan-in hub,
    # mirroring incomplete reference data that a careless INNER JOIN silently drops.
    seen = set()
    for r in rows:
        seen.add(r[2])
        seen.add(r[4])
    seen.discard(FANIN_HUB)
    with open(ACCT_PATH, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["Account", "Bank"])
        for a in sorted(seen):
            w.writerow([a, "001"])


if __name__ == "__main__":
    write()
    print(f"wrote {len(rows)} transactions -> {TRANS_PATH}")
    print(f"wrote accounts (fan-in hub '{FANIN_HUB}' intentionally omitted) -> {ACCT_PATH}")
