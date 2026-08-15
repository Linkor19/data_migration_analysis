SELECT w.wave_id, w.wave_name, w.country_code, w.source_system, w.cutover_date, w.status, count(DISTINCT c.customer_id) AS customers
FROM dim_wave w
LEFT JOIN customer c
ON c.wave_id = w.wave_id
GROUP BY w.wave_id, w.wave_name, w.country_code, w.source_system, w.cutover_date, w.status
ORDER BY w.wave_id;

-- 1 Overall assessment
-- An object counts as migrated only with status migrated/verified
-- AND a filled target_key — otherwise it does not exist in the new system.

SELECT me.wave_id, w.status AS wave_status, me.entity_type,
       count(*) AS total,
       round(100.0 * count(*) FILTER (
             WHERE me.status IN ('migrated','verified')
               AND me.target_key IS NOT NULL) / count(*), 1) AS migrated_pct,
       round(100.0 * count(*) FILTER (WHERE me.status = 'failed') / nullif(count(*) FILTER (
                   WHERE me.status IN ('migrated','verified','failed')), 0), 1) AS failed_of_attempted_pct,
       count(*) FILTER (WHERE me.status = 'blocked') AS blocked,
       count(*) FILTER (WHERE me.status = 'ready') AS ready,
       count(*) FILTER (WHERE me.status = 'not_started') AS not_started
FROM migration_entity me JOIN dim_wave w
ON w.wave_id = me.wave_id
GROUP BY me.wave_id, w.status, me.entity_type
ORDER BY me.wave_id, me.entity_type;

-- migrated_pct is low for wave 4 not because something broke, but because
-- half of its objects have not been sent yet. The metric comparable across
-- waves is the share of failed among those ALREADY attempted:
-- for all four waves it stays in the same corridor, so the quality of the
-- transfer itself did not degrade from wave to wave.


-- 2 Status and target key disagree

SELECT wave_id, entity_type, count(*) AS ghost_rows
FROM migration_entity
WHERE status IN ('migrated','verified') AND target_key IS NULL
GROUP BY wave_id, entity_type
ORDER BY ghost_rows DESC;

-- This is the price of the question "why do two metrics that look the same
-- diverge". Rule for the future: any indicator that can be obtained two ways
-- (by status and by presence of the key) we compute both ways and reconcile.
-- The full reconciliation is in the v_recon view:

SELECT * FROM v_recon ORDER BY wave_id, entity_type;


-- 3 main blocking reasons
-- The only wave where data cleanup can still change anything is the 4th.
-- In the closed waves the leftover blockers are what was deliberately deferred.

SELECT r.rule_code, r.rule_name, r.severity, r.cleanup_action,
       count(*) AS blocked_objects,
       count(*) FILTER (WHERE me.entity_type = 'customer') AS customers,
       count(*) FILTER (WHERE me.entity_type = 'account') AS accounts,
       count(*) FILTER (WHERE me.entity_type = 'standing_order') AS standing_orders
FROM migration_entity me JOIN dim_dq_rule r
ON r.rule_id = me.blocker_rule_id
WHERE me.status = 'blocked' AND me.wave_id = 4
GROUP BY r.rule_code, r.rule_name, r.severity, r.cleanup_action
ORDER BY blocked_objects DESC;

-- This is a working list for the cleanup team: sorted by number of objects,
-- every row already has its cleanup_action.


-- 4 data quality
-- Cleanup priority is built on open. fixed and waived are shown next to it
-- so it is visible where the work is done and where it is knowingly not done.

SELECT r.rule_code, r.rule_name, r.severity,
       count(*) FILTER (WHERE i.status = 'open') AS open_cnt,
       count(*) FILTER (WHERE i.status = 'fixed') AS fixed_cnt,
       count(*) FILTER (WHERE i.status = 'waived') AS waived_cnt,
       round(100.0 * count(*) FILTER (WHERE i.status = 'fixed') / count(*), 1) AS fixed_pct
FROM dq_issue i JOIN dim_dq_rule r
ON r.rule_id = i.rule_id
JOIN customer c
ON c.customer_id = i.customer_id
WHERE c.wave_id = 4
GROUP BY r.rule_code, r.rule_name, r.severity
ORDER BY (r.severity = 'blocker') DESC, open_cnt DESC;

-- Order of work: blockers first (without them the object physically will not
-- move), inside — by number of open findings. A rule with a large open but
-- severity warning (a missing communication language, for example) does not
-- get into the queue before cutover.

-- 5 Loss of the key audience
-- Computed WITHIN one wave — otherwise the index ranks project stages.
-- Both components are normalized to the maximum over the sample, so the
-- division has to be real: cnt / max_cnt on bigint gives 0 for every row
-- except the largest, and the whole volume weight silently disappears.

WITH base AS (
    SELECT c.segment, c.source_system, c.status,
           count(*) AS cnt,
           count(*) FILTER (WHERE me.status = 'blocked' OR me.status = 'failed') AS problem_cnt
    FROM migration_entity me
    JOIN customer c ON c.customer_id = me.entity_id
    WHERE me.entity_type = 'customer'
      AND me.wave_id = 4
    GROUP BY c.segment, c.source_system, c.status
)
SELECT segment, source_system, status, cnt, problem_cnt,
       round(problem_cnt::numeric / cnt, 3) AS problem_rate,
       round(0.5 * cnt::numeric / max(cnt) OVER () + 0.5 * (problem_cnt::numeric / cnt) / max(problem_cnt::numeric / cnt) OVER (), 3) AS priority_index
FROM base
WHERE cnt >= 30           -- groups under 30 are not ranked: the share is unstable
ORDER BY priority_index DESC;


-- 6 segments sensitive to the move
-- The target platform is built on LEGACY_B, so LEGACY_A customers get their
-- details changed and LEGACY_B customers mostly do not. This is not
-- "LEGACY_A is worse" — it is an architectural consequence of the chosen
-- target system, and it sets the communication volume for all remaining waves.

SELECT c.source_system,
       count(*) AS customers,
       round(100.0 * count(*) FILTER (WHERE ci.iban_changes > 0) / count(*), 1) AS iban_change_pct,
       round(100.0 * count(*) FILTER (WHERE ci.card_reissue_flag) / count(*), 1) AS card_reissue_pct,
       round(100.0 * count(*) FILTER (WHERE ci.standing_orders_affected > 0)/ count(*), 1) AS so_affected_pct,
       round(100.0 * count(*) FILTER (WHERE ci.impact_level = 'high') / count(*), 1) AS high_impact_pct
FROM customer c
JOIN customer_impact ci ON ci.customer_id = c.customer_id
GROUP BY c.source_system
ORDER BY c.source_system;

-- The same split inside one wave — a check that it is the system and not the
-- country: wave 3 carries both systems at once.

SELECT c.wave_id, c.source_system,
       count(*) AS customers,
       round(100.0 * count(*) FILTER (WHERE ci.iban_changes > 0) / count(*), 1) AS iban_change_pct
FROM customer c
JOIN customer_impact ci ON ci.customer_id = c.customer_id
WHERE c.wave_id IN (3, 4)
GROUP BY c.wave_id, c.source_system
ORDER BY c.wave_id, c.source_system;