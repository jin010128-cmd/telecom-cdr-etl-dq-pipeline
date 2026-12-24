"""发布：把当天的输出合并进 reports/ 下的累计报表（按日期幂等更新：先删当天旧行再写入）。

报表被 BLOCKED（严重质量问题）时，只发布质量结果，不发布业务指标。
同时在 reports/run_history.csv 追加一条运行记录。
"""
import argparse, csv
from datetime import datetime
from pathlib import Path
import duckdb

BUSINESS = ["daily_kpi", "hourly_kpi", "top_grids"]
QUALITY = ["dq_results", "dq_anomalies"]


def upsert(con, reports, out, name, day):
    new = out / f"{name}.csv"
    if not new.exists():
        return
    target = reports / f"{name}.csv"
    new_sql = f"SELECT * FROM read_csv('{new}', header=true, all_varchar=true)"
    if target.exists():
        sql = (f"SELECT * FROM read_csv('{target}', header=true, all_varchar=true) WHERE date <> '{day}' "
               f"UNION ALL BY NAME {new_sql}")
    else:
        sql = new_sql
    order = "date" + (", hour::INT" if name == "hourly_kpi" else ", rank::INT" if name == "top_grids" else "")
    tmp = target.with_suffix(".tmp")
    con.execute(f"COPY (SELECT * FROM ({sql}) ORDER BY {order}) TO '{tmp}' (HEADER)")
    tmp.replace(target)  # 写完再替换，避免中途失败损坏累计报表


def main():
    ap = argparse.ArgumentParser()
    for k in ["date", "status", "run-id", "seconds", "source", "root"]:
        ap.add_argument(f"--{k}", required=True)
    a = ap.parse_args()
    root = Path(a.root); reports = root / "reports"; out = root / "data" / "out" / a.date
    reports.mkdir(exist_ok=True)
    con = duckdb.connect()
    tables = QUALITY + (BUSINESS if a.status == "SUCCESS" else [])
    for name in tables:
        upsert(con, reports, out, name, a.date)
    if a.status != "SUCCESS":  # 被阻断的日期：撤下旧的业务指标，防止下游读到可疑数据
        for name in BUSINESS:
            t = reports / f"{name}.csv"
            if t.exists():
                tmp = t.with_suffix(".tmp")
                con.execute(f"COPY (SELECT * FROM read_csv('{t}', header=true, all_varchar=true) "
                            f"WHERE date <> '{a.date}') TO '{tmp}' (HEADER)")
                tmp.replace(t)

    dq = list(csv.DictReader(open(out / "dq_results.csv", encoding="utf-8")))
    raw = con.execute(f"SELECT count(*) FROM read_parquet('{root}/data/staging/{a.date}.parquet')").fetchone()[0]
    clean = con.execute(f"SELECT count(*) FROM read_parquet('{root}/data/clean/{a.date}.parquet')").fetchone()[0]
    hist = reports / "run_history.csv"
    new_file = not hist.exists()
    with open(hist, "a", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        if new_file:
            w.writerow(["run_id", "date", "finished_at", "seconds", "source", "raw_rows", "clean_rows",
                        "dq_warn", "dq_fail", "status"])
        w.writerow([a.run_id, a.date, datetime.now().isoformat(timespec="seconds"), a.seconds,
                    a.source.split(":")[0], raw, clean,
                    sum(r["status"] == "WARN" for r in dq), sum(r["status"] == "FAIL" for r in dq), a.status])
    print(f"已发布 {a.date}：{', '.join(tables)}；状态 {a.status}")


if __name__ == "__main__":
    main()
