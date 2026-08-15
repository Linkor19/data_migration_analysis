import os
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
import scipy.stats as stats
from dotenv import load_dotenv
from sqlalchemy import create_engine

pd.options.display.max_columns = None
pd.set_option('display.width', 200)

load_dotenv()
engine = create_engine(f"postgresql+psycopg2://postgres:{os.getenv('DBCON')}/bank_proj")


sql = """
with assigned as (
    select c.customer_id, c.wave_id, min(c.variant) as variant,
           bool_or(c.delivered_at is not null) as delivered, w.cutover_date
    from communication c
    join dim_wave w on w.wave_id = c.wave_id
    where c.variant is not null
    group by c.customer_id, c.wave_id, w.cutover_date
),
mobile as (
    select a.customer_id, count(distinct e.event_id) as mobile_events
    from assigned a
    join app_event e on e.customer_id = a.customer_id
    where e.platform in ('ios', 'android')
      and e.event_ts >= a.cutover_date - interval '111 day'
      and e.event_ts <  a.cutover_date - interval '21 day'
    group by a.customer_id
),
orders as (
    select customer_id, count(updated_after_notice_at) as so_updated
    from standing_order where status = 'active' group by customer_id
)
select a.customer_id, a.wave_id, a.variant, a.delivered,
       coalesce(m.mobile_events, 0) as mobile_events,
       (o.so_updated > 0) as converted
from assigned a
join orders o on o.customer_id = a.customer_id
left join mobile m on m.customer_id = a.customer_id
"""

df = pd.read_sql(sql, engine)
df['mobile_active'] = df['mobile_events'] >= 10

print('participants =', len(df))
print(df.groupby('variant').agg(n=('customer_id', 'size'),
                                delivered=('delivered', 'mean'),
                                converted=('converted', 'mean')).round(3))
expected_share = np.array([0.40, 0.40, 0.20])

for wave in ['all', 1, 2, 3, 4]:
    part = df if wave == 'all' else df[df['wave_id'] == wave]
    observed = part['variant'].value_counts()[['A_push', 'B_email', 'control']].values
    expected = observed.sum() * expected_share
    chi2 = ((observed - expected) ** 2 / expected).sum()
    p = 1 - stats.chi2.cdf(chi2, df=2)
    print(f'wave {wave}: n = {observed.sum()}, '
          f'split = {(observed / observed.sum() * 100).round(1)}, '
          f'chi2 = {chi2:.2f}, p = {p:.4f}')

# Wave 4: 47.0 / 32.7 / 20.3 at p < 0.0001 — this is SRM. The wave 4 result
# is not evidence until the reason for the skew is found.


# --- 2. Z-test for two proportions -------------------------------------------

def z_test(part, group_a, group_b):
    a = part[part['variant'] == group_a]['converted']
    b = part[part['variant'] == group_b]['converted']
    n_a, n_b = a.count(), b.count()
    p_a, p_b = a.mean(), b.mean()

    p_pool = (a.sum() + b.sum()) / (n_a + n_b)
    se_pool = np.sqrt(p_pool * (1 - p_pool) * (1 / n_a + 1 / n_b))
    z = (p_a - p_b) / se_pool
    p_value = 2 * (1 - stats.norm.cdf(abs(z)))

    # the confidence interval of the difference uses the unpooled variance
    se_diff = np.sqrt(p_a * (1 - p_a) / n_a + p_b * (1 - p_b) / n_b)
    ci = (p_a - p_b - 1.96 * se_diff, p_a - p_b + 1.96 * se_diff)

    print(f'{group_a} vs {group_b}: {p_a:.3f} vs {p_b:.3f}, '
          f'diff = {(p_a - p_b) * 100:+.1f} pp, '
          f'CI = [{ci[0] * 100:+.1f}, {ci[1] * 100:+.1f}], '
          f'z = {z:.2f}, p = {p_value:.4f}')


# --- 3. ITT: effect on everyone assigned -------------------------------------

print('\nITT, everyone assigned:')
z_test(df, 'A_push', 'control')
z_test(df, 'B_email', 'control')
z_test(df, 'A_push', 'B_email')

# No difference. But the average zero hides two things.
# First: deliverability is a property of the channel. Push reaches 66% of the
# recipients, email 92%, and ITT counts push on those it never reached too.

print('\ndeliverability:')
print((df.groupby('variant')['delivered'].mean() * 100).round(1))


# --- 4. Heterogeneity: the effect differs across segments --------------------
# The split by delivery fact is no longer a randomized comparison (delivery
# depends on marketing consent and on having an email), so this is exploratory
# analysis, not proof.

delivered = df[df['delivered']]

for is_mobile in [True, False]:
    part = delivered[delivered['mobile_active'] == is_mobile]
    print(f"\n{'mobile-active' if is_mobile else 'the rest'}, n = {len(part)}:")
    z_test(part, 'A_push', 'B_email')
    z_test(part, 'A_push', 'control')

# Conclusion: push works only on active app users, on the rest email is no
# worse. A single channel for everyone loses the effect on both halves.


# --- 5. Chart ----------------------------------------------------------------

rates = (delivered.pivot_table(index='mobile_active', columns='variant',
                               values='converted', aggfunc='mean') * 100)
rates.index = ['the rest', 'mobile-active']

ax = rates.plot(kind='bar', figsize=(8, 5), width=0.75, colormap='Set2')
plt.title('Share of customers who updated the standing order, delivered only')
plt.ylabel('%')
plt.xlabel('')
plt.xticks(rotation=0)
plt.grid(axis='y', linestyle='--', alpha=0.5)
plt.legend(title='variant')

for p in ax.patches:
    ax.annotate(f'{p.get_height():.1f}%',
                (p.get_x() + p.get_width() / 2, p.get_height()),
                ha='center', va='bottom', fontsize=9)

plt.tight_layout()
plt.savefig('docs/ab_test.png', dpi=120)
plt.show()
