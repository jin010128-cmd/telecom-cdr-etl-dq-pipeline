-- 03 报表层：从清洗层一次扫描生成三张日报
--   daily_kpi   每日总量：短信、通话、流量、活跃网格、国际通话占比、流量高峰小时
--   hourly_kpi  按小时的话务和流量曲线
--   top_grids   流量最高的 20 个网格（热点网格，容量关注对象）
-- 口径：只统计当地日期 = 文件日期的记录（跨日记录由质量检查单独报告）
CREATE TEMP TABLE day AS
SELECT
    square_id, interval_start, country_code,
    sms_in + sms_out   AS sms,
    call_in + call_out AS calls,
    internet,
    hour(interval_start) AS hr
FROM read_parquet('{{CLEAN}}/{{DATE}}.parquet')
WHERE CAST(interval_start AS DATE) = DATE '{{DATE}}';

CREATE TEMP TABLE hourly AS
SELECT DATE '{{DATE}}' AS date, hr AS hour,
       round(sum(sms), 2) AS sms, round(sum(calls), 2) AS calls, round(sum(internet), 2) AS internet
FROM day GROUP BY hr;

COPY (SELECT * FROM hourly ORDER BY hour) TO '{{OUT}}/hourly_kpi.csv' (HEADER);

COPY (
    SELECT
        DATE '{{DATE}}'                                   AS date,
        count(*)                                          AS records,
        count(DISTINCT square_id)                         AS active_squares,
        count(DISTINCT interval_start)                    AS intervals,
        round(sum(sms), 2)                                AS sms_total,
        round(sum(calls), 2)                              AS calls_total,
        round(sum(internet), 2)                           AS internet_total,
        round(sum(calls) FILTER (WHERE country_code <> 39) / nullif(sum(calls), 0), 4) AS intl_call_share,
        (SELECT hour FROM hourly ORDER BY internet DESC LIMIT 1) AS peak_internet_hour
    FROM day
) TO '{{OUT}}/daily_kpi.csv' (HEADER);

COPY (
    WITH g AS (
        SELECT square_id, sum(internet) AS internet FROM day GROUP BY square_id
    )
    SELECT DATE '{{DATE}}' AS date,
           row_number() OVER (ORDER BY internet DESC, square_id) AS rank,
           square_id,
           round(internet, 2) AS internet,
           round(internet / sum(internet) OVER (), 5) AS share
    FROM g
    QUALIFY rank <= 20
    ORDER BY rank
) TO '{{OUT}}/top_grids.csv' (HEADER);

SELECT records, active_squares, intervals, internet_total, peak_internet_hour
FROM read_csv('{{OUT}}/daily_kpi.csv');
