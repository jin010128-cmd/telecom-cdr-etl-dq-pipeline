-- 01 原始层（staging）：按“全部字符串”读入原始文本，不做任何转换
-- 目的：保留脏数据原样，交给清洗层和质量检查处理；转成 Parquet 列存，后续步骤只读需要的列
-- 源文件：制表符分隔、无表头，字段为空表示该时段没有对应活动
COPY (
    SELECT
        square_id, time_interval, country_code,
        sms_in, sms_out, call_in, call_out, internet,
        DATE '{{DATE}}'             AS file_date,
        current_timestamp           AS load_ts
    FROM read_csv('{{RAW}}',
        delim = '\t', header = false, quote = '', escape = '',
        auto_detect = false, null_padding = true, strict_mode = false,
        columns = {'square_id': 'VARCHAR', 'time_interval': 'VARCHAR', 'country_code': 'VARCHAR',
                   'sms_in': 'VARCHAR', 'sms_out': 'VARCHAR', 'call_in': 'VARCHAR',
                   'call_out': 'VARCHAR', 'internet': 'VARCHAR'})
) TO '{{STAGING}}/{{DATE}}.parquet' (FORMAT PARQUET, COMPRESSION ZSTD);

SELECT count(*) AS staged_rows FROM read_parquet('{{STAGING}}/{{DATE}}.parquet');
