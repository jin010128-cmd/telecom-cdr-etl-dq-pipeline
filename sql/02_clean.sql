-- 02 清洗层（clean）：类型转换、时区换算、剔除无效记录、去除完全重复
-- 口径：
--   * 时间：time_interval 为 UTC 毫秒时间戳，换算为米兰当地时间（Europe/Rome），代表 10 分钟时段的起点
--   * 指标：字段为空 = 该时段无此类活动，按 0 计；负值视为无效，置为 0 并由质量检查单独计数
--   * 有效记录：square_id 在 1..网格数之内、时间与国家码可解析
--   * 完全重复（所有字段相同）只保留一条；键重复但数值不同的记录保留，由质量检查报警
COPY (
    WITH typed AS (
        SELECT
            TRY_CAST(square_id     AS INTEGER) AS square_id,
            TRY_CAST(time_interval AS BIGINT)  AS ts_ms,
            TRY_CAST(country_code  AS INTEGER) AS country_code,
            TRY_CAST(sms_in   AS DOUBLE) AS sms_in,
            TRY_CAST(sms_out  AS DOUBLE) AS sms_out,
            TRY_CAST(call_in  AS DOUBLE) AS call_in,
            TRY_CAST(call_out AS DOUBLE) AS call_out,
            TRY_CAST(internet AS DOUBLE) AS internet,
            file_date
        FROM read_parquet('{{STAGING}}/{{DATE}}.parquet')
    ),
    valid AS (
        SELECT DISTINCT *          -- 去除完全重复
        FROM typed
        WHERE square_id BETWEEN 1 AND {{EXPECTED_SQUARES}}
          AND ts_ms IS NOT NULL
          AND country_code IS NOT NULL
    )
    SELECT
        square_id,
        timezone('Europe/Rome', to_timestamp(ts_ms / 1000)) AS interval_start,
        country_code,
        greatest(coalesce(sms_in,   0), 0) AS sms_in,
        greatest(coalesce(sms_out,  0), 0) AS sms_out,
        greatest(coalesce(call_in,  0), 0) AS call_in,
        greatest(coalesce(call_out, 0), 0) AS call_out,
        greatest(coalesce(internet, 0), 0) AS internet,
        file_date
    FROM valid
    ORDER BY square_id, interval_start      -- 按网格排序，提升 Parquet 压缩率和按网格过滤的效率
) TO '{{CLEAN}}/{{DATE}}.parquet' (FORMAT PARQUET, COMPRESSION ZSTD);

SELECT count(*) AS clean_rows, count(DISTINCT square_id) AS squares
FROM read_parquet('{{CLEAN}}/{{DATE}}.parquet');
