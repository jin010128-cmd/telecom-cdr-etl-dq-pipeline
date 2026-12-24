"""执行一个 SQL 文件：替换参数占位符，逐条执行，打印每条语句耗时和最后一条查询的结果。

占位符：{{DATE}} {{RAW}} {{STAGING}} {{CLEAN}} {{OUT}} {{REPORTS}}
        {{EXPECTED_SQUARES}} {{EXPECTED_INTERVALS}} {{VOLUME_TOLERANCE}}
"""
import argparse, re, sys, time
from pathlib import Path
import duckdb


def render(sql, params):
    out = sql
    for k, v in params.items():
        out = out.replace("{{" + k + "}}", str(v))
    left = re.findall(r"\{\{\w+\}\}", out)
    if left:
        sys.exit(f"未替换的占位符：{sorted(set(left))}")
    return out


def statements(sql):
    # 去掉注释行，按分号拆成语句
    body = "\n".join(l for l in sql.splitlines() if not l.strip().startswith("--"))
    return [s.strip() for s in body.split(";") if s.strip()]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("sql_file"); ap.add_argument("--date", required=True); ap.add_argument("--root", default=".")
    ap.add_argument("--expected-squares", default=10000); ap.add_argument("--expected-intervals", default=144)
    ap.add_argument("--volume-tolerance", default=0.30); ap.add_argument("--raw", default=None)
    ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args()
    root = Path(a.root).resolve()
    out_dir = root / "data" / "out" / a.date
    out_dir.mkdir(parents=True, exist_ok=True)
    params = dict(DATE=a.date, RAW=a.raw or root / "data" / "raw" / f"{a.date}.txt",
                  STAGING=root / "data" / "staging", CLEAN=root / "data" / "clean", OUT=out_dir,
                  REPORTS=root / "reports", EXPECTED_SQUARES=a.expected_squares,
                  EXPECTED_INTERVALS=a.expected_intervals, VOLUME_TOLERANCE=a.volume_tolerance)
    sql = render(Path(a.sql_file).read_text(encoding="utf-8"), params)
    con = duckdb.connect()
    # 历史日报（供稳定性检查用）：首次运行时还没有，建一张空表
    hist = root / "reports" / "daily_kpi.csv"
    if hist.exists():
        con.execute(f"CREATE TEMP VIEW hist_daily AS SELECT * FROM read_csv('{hist}', header=true)")
    else:
        con.execute("CREATE TEMP TABLE hist_daily(date DATE, records BIGINT, internet_total DOUBLE)")
    t_all = time.perf_counter(); res = None
    for i, stmt in enumerate(statements(sql), 1):
        t = time.perf_counter()
        try:
            res = con.execute(stmt)
        except Exception as e:
            print(f"第 {i} 条语句失败：{e}\n{stmt[:300]}", file=sys.stderr); sys.exit(1)
        if not a.quiet:
            print(f"语句 {i} 完成，用时 {time.perf_counter() - t:.2f} 秒")
    if res is not None and res.description:
        cols = [c[0] for c in res.description]
        for row in res.fetchall():
            print("  " + ", ".join(f"{c}={v}" for c, v in zip(cols, row)))
    print(f"{Path(a.sql_file).name} 总用时 {time.perf_counter() - t_all:.2f} 秒")


if __name__ == "__main__":
    main()
