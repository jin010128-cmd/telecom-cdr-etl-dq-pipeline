-- 04 数据质量检查：11 项规则，覆盖完整性、有效性、唯一性、一致性、稳定性
-- 结果：dq_results.csv（每项检查一行）与 dq_anomalies.csv（需要排查的具体对象）
-- 状态：PASS / WARN / FAIL / INFO / SKIP；severity=critical 的 FAIL 会阻止当天报表发布
CREATE TEMP TABLE raw AS SELECT * FROM read_parquet('{{STAGING}}/{{DATE}}.parquet');
CREATE TEMP TABLE cln AS SELECT * FROM read_parquet('{{CLEAN}}/{{DATE}}.parquet');

CREATE TEMP TABLE m AS
SELECT
    (SELECT count(*) FROM raw)                                                       AS raw_rows,
    (SELECT count(*) FROM raw WHERE TRY_CAST(square_id AS INTEGER) IS NULL
                                 OR TRY_CAST(time_interval AS BIGINT) IS NULL
                                 OR TRY_CAST(country_code AS INTEGER) IS NULL)        AS unparseable,
    (SELECT count(*) FROM raw WHERE TRY_CAST(square_id AS INTEGER) NOT BETWEEN 1 AND {{EXPECTED_SQUARES}}) AS sq_out_of_range,
    (SELECT count(*) FROM raw WHERE least(TRY_CAST(sms_in AS DOUBLE), TRY_CAST(sms_out AS DOUBLE),
                                          TRY_CAST(call_in AS DOUBLE), TRY_CAST(call_out AS DOUBLE),
                                          TRY_CAST(internet AS DOUBLE)) < 0)          AS negative_values,
    (SELECT count(*) - count(DISTINCT (square_id, time_interval, country_code, sms_in, sms_out, call_in, call_out, internet)) FROM raw) AS exact_dups,
    (SELECT count(*) FROM (SELECT square_id, interval_start, country_code FROM cln
                           GROUP BY ALL HAVING count(*) > 1))                         AS key_conflicts,
    (SELECT count(*) FROM cln WHERE CAST(interval_start AS DATE) <> DATE '{{DATE}}')  AS off_day_rows,
    (SELECT count(*) FROM cln)                                                       AS clean_rows,
    (SELECT count(*) FROM cln WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}')  AS day_rows,
    (SELECT count(DISTINCT interval_start) FROM cln WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}') AS intervals,
    (SELECT count(DISTINCT square_id) FROM cln)                                      AS squares,
    (SELECT avg(CASE WHEN internet IS NULL OR internet = '' THEN 1.0 ELSE 0 END) FROM raw) AS internet_null_rate,
    (SELECT sum(internet) FROM cln WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}') AS internet_total;

-- 前 7 个有数据的日期（不含当天）作为稳定性基线
CREATE TEMP TABLE base AS
SELECT avg(TRY_CAST(records AS DOUBLE)) AS avg_records, avg(TRY_CAST(internet_total AS DOUBLE)) AS avg_internet, count(*) AS n
FROM (SELECT * FROM hist_daily WHERE CAST(date AS DATE) < DATE '{{DATE}}' AND TRY_CAST(records AS DOUBLE) > 0
      ORDER BY date DESC LIMIT 7);

CREATE TEMP TABLE res AS
WITH c AS (
    SELECT 'C01' id, '完整性' dim, '当天有效记录数 > 0' name,
           day_rows::DOUBLE v, '> 0' thr,
           CASE WHEN day_rows > 0 THEN 'PASS' ELSE 'FAIL' END st, 'critical' sev, '原始 ' || raw_rows || ' 行' note FROM m
    UNION ALL SELECT 'C02', '有效性', '无法解析的记录占比', round(unparseable / nullif(raw_rows, 0), 6), '<= 0.1%（> 5% 阻断）',
           CASE WHEN unparseable / nullif(raw_rows, 0) > 0.05 THEN 'FAIL'
                WHEN unparseable / nullif(raw_rows, 0) > 0.001 THEN 'WARN' ELSE 'PASS' END,
           CASE WHEN unparseable / nullif(raw_rows, 0) > 0.05 THEN 'critical' ELSE 'warning' END,
           unparseable || ' 行' FROM m
    UNION ALL SELECT 'C03', '有效性', '网格编号超出范围的记录数', sq_out_of_range, '= 0',
           CASE WHEN sq_out_of_range = 0 THEN 'PASS' ELSE 'WARN' END, 'warning', '' FROM m
    UNION ALL SELECT 'C04', '有效性', '指标为负值的记录数', negative_values, '= 0',
           CASE WHEN negative_values = 0 THEN 'PASS' ELSE 'WARN' END, 'warning', '清洗层已置为 0' FROM m
    UNION ALL SELECT 'C05', '唯一性', '完全重复记录占比', round(exact_dups / nullif(raw_rows, 0), 6), '<= 0.5%（> 5% 阻断）',
           CASE WHEN exact_dups / nullif(raw_rows, 0) > 0.05 THEN 'FAIL'
                WHEN exact_dups / nullif(raw_rows, 0) > 0.005 THEN 'WARN' ELSE 'PASS' END,
           CASE WHEN exact_dups / nullif(raw_rows, 0) > 0.05 THEN 'critical' ELSE 'warning' END,
           exact_dups || ' 行，清洗层已去重' FROM m
    UNION ALL SELECT 'C06', '唯一性', '主键（网格、时段、国家）冲突组数', key_conflicts, '= 0',
           CASE WHEN key_conflicts = 0 THEN 'PASS' ELSE 'WARN' END, 'warning', '同一主键数值不同，需与上游核对' FROM m
    UNION ALL SELECT 'C07', '一致性', '当地日期与文件日期不一致的记录占比', round(off_day_rows / nullif(clean_rows, 0), 6), '<= 1%',
           CASE WHEN off_day_rows / nullif(clean_rows, 0) <= 0.01 THEN 'PASS' ELSE 'WARN' END, 'warning',
           off_day_rows || ' 行，不计入当天报表' FROM m
    UNION ALL SELECT 'C08', '完整性', '覆盖的时段数', intervals, '= {{EXPECTED_INTERVALS}}',
           CASE WHEN intervals = {{EXPECTED_INTERVALS}} THEN 'PASS' ELSE 'WARN' END, 'warning', '' FROM m
    UNION ALL SELECT 'C09', '完整性', '上报网格覆盖率', round(squares / {{EXPECTED_SQUARES}}, 4), '>= 99%',
           CASE WHEN squares / {{EXPECTED_SQUARES}} >= 0.99 THEN 'PASS' ELSE 'WARN' END, 'warning',
           ({{EXPECTED_SQUARES}} - squares) || ' 个网格无记录' FROM m
    UNION ALL SELECT 'C10', '稳定性', '当天有效记录数相对前 7 日均值的偏离',
           round(day_rows / nullif(avg_records, 0) - 1, 4), '±{{VOLUME_TOLERANCE}}',
           CASE WHEN n = 0 THEN 'SKIP' WHEN abs(day_rows / avg_records - 1) <= {{VOLUME_TOLERANCE}} THEN 'PASS' ELSE 'WARN' END,
           'warning', '基线天数 ' || n FROM m, base
    UNION ALL SELECT 'C11', '稳定性', '流量总量相对前 7 日均值的偏离',
           round(internet_total / nullif(avg_internet, 0) - 1, 4), '±{{VOLUME_TOLERANCE}}',
           CASE WHEN n = 0 THEN 'SKIP' WHEN abs(internet_total / avg_internet - 1) <= {{VOLUME_TOLERANCE}} THEN 'PASS' ELSE 'WARN' END,
           'warning', '基线天数 ' || n FROM m, base
    UNION ALL SELECT 'I01', '完整性', '流量字段为空的占比（空=无活动，仅记录）', round(internet_null_rate, 4), '-', 'INFO', 'info', '' FROM m
)
SELECT DATE '{{DATE}}' AS date, id AS check_id, dim AS dimension, name AS check_name,
       v AS value, thr AS threshold, st AS status, sev AS severity, note
FROM c;

COPY (SELECT * FROM res ORDER BY check_id) TO '{{OUT}}/dq_results.csv' (HEADER);

-- 异常明细：缺失时段（时段长度 = 1440 / 每日应有时段数 分钟）、无记录网格（最多 50 个）、主键冲突（最多 50 组）
COPY (
    WITH expected_iv AS (
        SELECT unnest(generate_series(TIMESTAMP '{{DATE}} 00:00:00', TIMESTAMP '{{DATE}} 23:59:59', INTERVAL (1440 // {{EXPECTED_INTERVALS}}) MINUTE)) AS iv
    ),
    missing_iv AS (
        SELECT 'missing_interval' AS type, strftime(iv, '%H:%M') AS object, '该时段无任何记录' AS detail
        FROM expected_iv WHERE iv NOT IN (SELECT interval_start FROM cln)
    ),
    silent_sq AS (
        SELECT 'silent_square' AS type, CAST(s AS VARCHAR) AS object, '全天无记录（断报或无活动）' AS detail
        FROM range(1, {{EXPECTED_SQUARES}} + 1) t(s)
        WHERE s NOT IN (SELECT square_id FROM cln)
        ORDER BY s LIMIT 50
    ),
    conflicts AS (
        SELECT 'key_conflict' AS type,
               square_id || ' / ' || strftime(interval_start, '%H:%M') || ' / ' || country_code AS object,
               count(*) || ' 条记录数值不同' AS detail
        FROM cln GROUP BY square_id, interval_start, country_code HAVING count(*) > 1
        ORDER BY square_id LIMIT 50
    )
    SELECT DATE '{{DATE}}' AS date, * FROM (
        SELECT * FROM missing_iv UNION ALL SELECT * FROM silent_sq UNION ALL SELECT * FROM conflicts)
) TO '{{OUT}}/dq_anomalies.csv' (HEADER);

SELECT check_id, status, value FROM res WHERE status NOT IN ('PASS', 'INFO') ORDER BY check_id;
