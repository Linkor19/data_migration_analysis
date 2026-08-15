# Findings: one migration wave and what it costs

What was measured: `sql/analysis.sql` (goals 1–5) and `ab_test.py` (goal 6).
Data: `bank_proj` in PostgreSQL, 1.84 million rows, 10 000 customers,
period 09.2024 – 08.2026.
The dashboard for goals 1–5 is built in Power BI, screenshot: `img.png`.

---

## Summary

1. **Only one wave is still open — wave 4 (LT), cutover 27.06.2026.**
   Everything we can still change is there. Waves 1–3 are closed. We use them
   as a baseline, not as a place to work.
2. **The migration itself did not get worse over time.** The share of `failed`
   objects stays between 1.0% and 1.7% in waves 1–3.
3. **The top blocker is DQ007** — a standing order that points to a closed or
   unknown account: 137 blocked objects out of 271 in wave 4.
4. **The size of the customer impact depends on the source system, not on the
   country.** For `LEGACY_A` customers the IBAN changes in 92% of cases.
   For `LEGACY_B` it is 20%.
5. **Push works only for active app users.** On average there is no difference
   between channels. In the mobile-active segment push gives +10.2 pp more
   standing order updates than email.

---

## 1. Why we cannot compare countries here

Every country migrates in its own waves: EE in waves 1–2, LV in wave 3,
LT in wave 4. Country and wave are the same split under two names.

| Wave | Country | Status | Customers | Migrated |
|---|---|---|---|---|
| 1 | EE | completed | 2 702 | 98.1% |
| 2 | EE | completed | 1 754 | 97.4% |
| 3 | LV | completed | 2 999 | 98.3% |
| 4 | LT | **in_progress** | 2 545 | 32.1% |

It is easy to look at this table and say "Lithuania migrates worse than the
others". This is only another way to say "wave 4 is still running". Half of
the objects in wave 4 were never sent yet: 792 customers are `ready` and
694 are `not_started`.

The metric we *can* compare between waves is the share of `failed` objects
among the objects we already tried to move: 1.2% / 1.7% / 1.2% in the closed
waves. The jump to 8.2% in wave 4 only shows that the denominator is not full
yet. For an open wave the right answer is a readiness view, not a percentage
of migrated objects.

## 2. Readiness of wave 4

271 blocked objects. All of them are blocked by `blocker` level rules:

| Rule | Problem | Objects | Action |
|---|---|---|---|
| DQ007 | standing order points to a closed or unknown account | 137 | `cancel_or_repoint` |
| DQ004 | IBAN fails the checksum | 58 | `manual_review` |
| DQ005 | same national id in both source systems | 38 | `merge_golden_record` |
| DQ011 | legacy product has no target product | 37 | product owner decision |
| DQ006 | no national id | 1 | `manual_review` |

DQ007 is first not only because of its size. A standing order is a monthly
payment, so the customer sees the problem at once.

**The list uses open issues only.** `dq_issue` for wave 4 holds 1 336 rows:
487 are already fixed and 84 are waived. If we count all rows, the top of the
list becomes work that is already done — for DQ007, 118 issues out of 213 are
closed.

One more point: 172 open DQ001 issues (no phone number) do not block the
migration. But this is exactly the group that will not receive the message
about new account details.

## 3. Source vs target check

`v_recon` shows a gap of 1.2–2.6% of objects and 1.2–1.9% of balances in the
closed waves. Part of this gap is 96 rows with status `migrated` or `verified`
and an empty `target_key`. On paper they moved, but there is no key in the
target system.

A simple rule follows from this. If a number can be calculated in two ways —
by status and by the target key — calculate it both ways and compare. The
difference between the two methods is exactly these rows: 19 accounts in
wave 3, 18 in wave 1, and so on. Inside one wave this is a fraction of a
percent. In a migration sign-off report these are objects that do not exist
in the new system.

## 4. Who is affected by the move

The target platform is built on LEGACY_B. This is why the account details
change for LEGACY_A customers:

| Source system | Customers | IBAN changes | Card reissue | Standing orders affected | impact = high |
|---|---|---|---|---|---|
| LEGACY_A | 5 375 | 91.7% | 66.3% | 49.8% | 49.6% |
| LEGACY_B | 4 625 | 20.5% | 15.3% | 11.1% | 7.7% |

This is not a country effect. Wave 3 carries both systems at the same time and
shows the same gap (92.5% against 20.8%). Wave 4 shows it too (90.8% against
20.7%).

Planning follows from this: the volume of customer messages and support calls
for the next waves should be estimated from the number of LEGACY_A customers,
not from the total number of customers.

**Customers who need to act but cannot be reached.** Wave 4 has 1 424 customers
with `action_required_flag`. 412 of them cannot receive a message: 409 have no
marketing consent and 4 have neither a phone number nor an email. That is
28.9%. A normal mailing will not work for them. They need an in-app screen or
a call from the branch.

## 5. A/B test: which channel to use

The metric is the share of customers who updated at least one active standing
order before cutover. The unit is a customer, not a message. Push and email
groups get two messages (notice and reminder) and the control group gets one,
so counting rows in `communication` would compare the number of letters
instead of the number of people.

**First we check the randomisation.** In wave 4 the split does not match the
plan of 40/40/20. The real split is 47.0 / 32.7 / 20.3, chi-square = 20.4,
p < 0.0001. This is a sample ratio mismatch. Until the reason is clear, the
result of wave 4 is not proof of anything.

**ITT, all assigned customers (n = 3 191):** push 21.7%, email 23.4%,
control 20.9%. Push against email is −1.6 pp with p = 0.33. There is no
difference.

This average zero hides two things.

*Delivery is a property of the channel.* Push reaches 66% of the customers and
email reaches 92%. ITT counts push also for the people who never got it.

*The effect is different in different segments.* The table below uses delivered
messages only. Customers are split by their activity in the mobile app during
the 90 days **before** the notice. The window closes before the mailing starts.
If we used the full history, the segment itself would depend on the treatment,
because push increases app activity.

| Segment | push | email | control | push − email |
|---|---|---|---|---|
| mobile-active (n = 967) | **29.5%** | 19.3% | 24.3% | **+10.2 pp**, p = 0.001 |
| others (n = 1 572) | 25.5% | 27.3% | 20.8% | −1.8 pp, p = 0.49 |

![Standing order update rate by variant and mobile activity](ab_test.png)

One limitation: the split by delivery is not a randomised comparison any more.
Delivery depends on marketing consent and on the email address. So these
numbers are exploratory. The proper next step is an experiment where the
channel is assigned by activity segment. It should run in the next wave.

**Recommendation:** push for active app users, email for everyone else.
One channel for all customers loses the effect in both halves of the audience.

---

## Priorities

1. Unblock wave 4: 137 objects under DQ007, then DQ004 (58) and DQ005 (38).
   DQ011 (37) is not an analytics task. It needs a product owner decision on
   two products that are no longer sold.
2. Close DQ001 in wave 4 before the mailing (172 customers with no phone
   number). Otherwise the message about new account details will not reach them.
3. Choose the channel by app activity instead of using one channel for all.
4. For the 412 wave 4 customers with no communication channel: in-app screen
   and phone calls from the branch.

## What is not covered here

- Goal 8, silent churn: the drop in transaction activity after the move,
  measured as cohort retention. It can be calculated from `txn`, but it is not
  in this report.
- The data quality burn-down exists as a query (`sql/analysis.sql`, block 5)
  but is not on the dashboard. It answers the question "will we be ready before
  cutover", which the current open-issue counter does not answer.
- A forecast of the wave 4 readiness date based on the current cleanup speed.
