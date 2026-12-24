"""把 Kaggle 镜像的 CSV（带表头，datetime 为米兰当地时间字符串）转换为原始格式：
制表符分隔、无表头，字段顺序为 网格、UTC 毫秒时间戳、国家码、短信收、短信发、通话收、通话发、流量。
空值保持为空，交给清洗层按口径处理。
"""
import sys
import duckdb

src, dst = sys.argv[1], sys.argv[2]
con = duckdb.connect()
cur = con.execute(f"SELECT * FROM read_csv('{src}', header=true, all_varchar=true) LIMIT 0")
cols = {d[0].lower(): d[0] for d in cur.description}
need = ["datetime", "cellid", "countrycode", "smsin", "smsout", "callin", "callout", "internet"]
missing = [c for c in need if c not in cols]
if missing:
    sys.exit(f"Kaggle 文件缺少字段：{missing}，实际字段：{list(cols.values())}")
q = lambda c: '"' + cols[c] + '"'
con.execute(f"""
COPY (
    SELECT {q('cellid')},
           CAST(epoch_ms(timezone('Europe/Rome', TRY_CAST({q('datetime')} AS TIMESTAMP))) AS BIGINT),
           {q('countrycode')}, {q('smsin')}, {q('smsout')}, {q('callin')}, {q('callout')}, {q('internet')}
    FROM read_csv('{src}', header=true, all_varchar=true)
) TO '{dst}' (HEADER false, DELIMITER '\t', QUOTE '')
""")
