-- 旧版日报 SQL（重构前的写法，仅用于性能对比，管道不使用）
-- 典型问题：
--   1. 视图直接建在原始文本上，每次引用都要重新解析整份文本并重复清洗、去重
--   2. 每个指标一个标量子查询，同一份数据被扫描十几次
--   3. 小时曲线用相关子查询逐小时计算
--   4. 网格排名用“比我大的有几个”的自连接计数，复杂度随网格数平方增长
CREATE TEMP VIEW v_clean AS
SELECT DISTINCT
    TRY_CAST(square_id AS INTEGER) AS square_id,
    timezone('Europe/Rome', to_timestamp(TRY_CAST(time_interval AS BIGINT) / 1000)) AS interval_start,
    TRY_CAST(country_code AS INTEGER) AS country_code,
    greatest(coalesce(TRY_CAST(sms_in AS DOUBLE), 0), 0)   + greatest(coalesce(TRY_CAST(sms_out AS DOUBLE), 0), 0)  AS sms,
    greatest(coalesce(TRY_CAST(call_in AS DOUBLE), 0), 0)  + greatest(coalesce(TRY_CAST(call_out AS DOUBLE), 0), 0) AS calls,
    greatest(coalesce(TRY_CAST(internet AS DOUBLE), 0), 0) AS internet,
    -- 以下列只为让 DISTINCT 与清洗层口径一致（按原始各字段去重）
    TRY_CAST(sms_in AS DOUBLE) AS r1, TRY_CAST(sms_out AS DOUBLE) AS r2, TRY_CAST(call_in AS DOUBLE) AS r3,
    TRY_CAST(call_out AS DOUBLE) AS r4, TRY_CAST(internet AS DOUBLE) AS r5
FROM read_csv('{{RAW}}', delim = '\t', header = false, quote = '', escape = '',
              auto_detect = false, null_padding = true, strict_mode = false,
              columns = {'square_id': 'VARCHAR', 'time_interval': 'VARCHAR', 'country_code': 'VARCHAR',
                         'sms_in': 'VARCHAR', 'sms_out': 'VARCHAR', 'call_in': 'VARCHAR',
                         'call_out': 'VARCHAR', 'internet': 'VARCHAR'})
WHERE TRY_CAST(square_id AS INTEGER) BETWEEN 1 AND {{EXPECTED_SQUARES}}
  AND TRY_CAST(time_interval AS BIGINT) IS NOT NULL
  AND TRY_CAST(country_code AS INTEGER) IS NOT NULL;

COPY (
    SELECT
        DATE '{{DATE}}' AS date,
        (SELECT count(*) FROM v_clean WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}') AS records,
        (SELECT count(DISTINCT square_id) FROM v_clean WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}') AS active_squares,
        (SELECT count(DISTINCT interval_start) FROM v_clean WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}') AS intervals,
        (SELECT round(sum(sms), 2) FROM v_clean WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}') AS sms_total,
        (SELECT round(sum(calls), 2) FROM v_clean WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}') AS calls_total,
        (SELECT round(sum(internet), 2) FROM v_clean WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}') AS internet_total,
        round((SELECT sum(calls) FROM v_clean WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}' AND country_code <> 39)
            / (SELECT sum(calls) FROM v_clean WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}'), 4) AS intl_call_share,
        (SELECT hr FROM (SELECT hour(interval_start) AS hr, sum(internet) AS s FROM v_clean
                         WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}' GROUP BY 1) ORDER BY s DESC LIMIT 1) AS peak_internet_hour
) TO '{{OUT}}/legacy_daily_kpi.csv' (HEADER);

COPY (
    SELECT DATE '{{DATE}}' AS date, h.hour,
        (SELECT round(sum(sms), 2) FROM v_clean WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}' AND hour(interval_start) = h.hour) AS sms,
        (SELECT round(sum(calls), 2) FROM v_clean WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}' AND hour(interval_start) = h.hour) AS calls,
        (SELECT round(sum(internet), 2) FROM v_clean WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}' AND hour(interval_start) = h.hour) AS internet
    FROM (SELECT DISTINCT hour(interval_start) AS hour FROM v_clean WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}') h
    ORDER BY h.hour
) TO '{{OUT}}/legacy_hourly_kpi.csv' (HEADER);

COPY (
    WITH g AS (SELECT square_id, sum(internet) AS internet FROM v_clean
               WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}' GROUP BY square_id)
    SELECT * FROM (
        SELECT DATE '{{DATE}}' AS date,
               (SELECT count(*) FROM g g2 WHERE g2.internet > g.internet
                                              OR (g2.internet = g.internet AND g2.square_id < g.square_id)) + 1 AS rank,
               square_id,
               round(internet, 2) AS internet,
               round(internet / (SELECT sum(internet) FROM g), 5) AS share
        FROM g)
    WHERE rank <= 20 ORDER BY rank
) TO '{{OUT}}/legacy_top_grids.csv' (HEADER);
