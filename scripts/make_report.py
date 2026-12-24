"""根据 reports/ 下的累计报表生成 REPORT.md 和图表（运行概况、质量矩阵、近期指标）。"""
import argparse, csv


def f(x):
    try:
        return float(x)
    except (TypeError, ValueError):
        return 0.0
from collections import defaultdict
from pathlib import Path
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt


def read(p):
    return list(csv.DictReader(open(p, encoding="utf-8"))) if p.exists() else []


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--root", default="."); a = ap.parse_args()
    rep = Path(a.root) / "reports"; charts = rep / "charts"; charts.mkdir(parents=True, exist_ok=True)
    runs, kpi, hourly, dq = (read(rep / f"{n}.csv") for n in ["run_history", "daily_kpi", "hourly_kpi", "dq_results"])
    if not runs:
        return
    L = ["# 运行报告（自动生成）", "",
         f"最近一次运行：{runs[-1]['finished_at']}，日期 {runs[-1]['date']}，状态 **{runs[-1]['status']}**，"
         f"用时 {runs[-1]['seconds']} 秒；累计运行 {len(runs)} 次。", ""]

    # 质量矩阵：最近 14 个日期 × 各检查项
    by_date = defaultdict(dict)
    for r in dq:
        by_date[r["date"]][r["check_id"]] = r["status"]
    dates = sorted(by_date)[-14:]
    checks = sorted({r["check_id"] for r in dq})
    mark = {"PASS": "✅", "WARN": "⚠️", "FAIL": "❌", "SKIP": "–", "INFO": "ℹ️"}
    L += ["## 数据质量矩阵（最近 14 天）", "", "| 日期 | " + " | ".join(checks) + " |",
          "|---|" + "---|" * len(checks)]
    for d in dates:
        L.append(f"| {d} | " + " | ".join(mark.get(by_date[d].get(c, ""), "") for c in checks) + " |")
    names = {r["check_id"]: f"{r['dimension']}：{r['check_name']}" for r in dq}
    L += ["", "检查项说明：" + "；".join(f"{c} {names[c]}" for c in checks), ""]

    if kpi:
        L += ["## 日度指标（最近 7 天）", "", "| 日期 | 有效记录 | 活跃网格 | 时段数 | 短信 | 通话 | 流量 | 国际通话占比 | 流量高峰 |",
              "|---|---|---|---|---|---|---|---|---|"]
        for r in kpi[-7:]:
            L.append(f"| {r['date']} | {int(f(r['records'])):,} | {r['active_squares']} | {r['intervals']} | "
                     f"{f(r['sms_total']):,.0f} | {f(r['calls_total']):,.0f} | {f(r['internet_total']):,.0f} | "
                     f"{f(r['intl_call_share']):.1%} | {r['peak_internet_hour']}:00 |")
        x = [r["date"][5:] for r in kpi]
        fig, ax = plt.subplots(1, 2, figsize=(11, 3.4))
        ax[0].plot(x, [f(r["records"]) / 1e6 for r in kpi], marker="o", color="#1f5f8b")
        ax[0].set_title("Valid records per day (million)")
        ax[1].plot(x, [f(r["internet_total"]) / 1e6 for r in kpi], marker="o", color="#2a9d8f")
        ax[1].set_title("Internet activity per day (million units)")
        warn_dates = {d for d, c in by_date.items() if any(s in ("WARN", "FAIL") for k, s in c.items() if k in ("C10", "C11"))}
        for i, r in enumerate(kpi):
            if r["date"] in warn_dates:
                for axis, key, scale in ((ax[0], "records", 1e6), (ax[1], "internet_total", 1e6)):
                    axis.scatter(x[i], f(r[key]) / scale, s=90, facecolors="none", edgecolors="#d62828", linewidths=2)
        for axis in ax:
            axis.tick_params(axis="x", rotation=60, labelsize=7); axis.grid(alpha=.3)
        fig.tight_layout(); fig.savefig(charts / "daily_trend.png", dpi=130); plt.close(fig)
        L += ["", "![daily trend](charts/daily_trend.png)", "红圈 = 稳定性检查（C10/C11）报警的日期。", ""]

    if hourly:
        last = max(r["date"] for r in hourly)
        h = sorted((r for r in hourly if r["date"] == last), key=lambda r: int(r["hour"]))
        fig, ax = plt.subplots(figsize=(8, 3.2))
        for key, c in (("internet", "#2a9d8f"), ("calls", "#1f5f8b"), ("sms", "#e9c46a")):
            v = [f(r[key]) for r in h]; mx = max(v) or 1
            ax.plot([int(r["hour"]) for r in h], [y / mx for y in v], label=key, color=c, marker=".")
        ax.set_title(f"Hourly profile on {last} (scaled to daily peak = 1)"); ax.set_xticks(range(0, 24, 2))
        ax.legend(); ax.grid(alpha=.3); fig.tight_layout(); fig.savefig(charts / "hourly_profile.png", dpi=130); plt.close(fig)
        L += [f"## 小时曲线（{last}）", "", "![hourly profile](charts/hourly_profile.png)", ""]

    L += ["## 最近 10 次运行", "", "| run_id | 日期 | 用时(秒) | 原始行 | 清洗后 | WARN | FAIL | 状态 |", "|---|---|---|---|---|---|---|---|"]
    for r in runs[-10:]:
        L.append(f"| {r['run_id']} | {r['date']} | {r['seconds']} | {int(r['raw_rows']):,} | {int(r['clean_rows']):,} | "
                 f"{r['dq_warn']} | {r['dq_fail']} | {r['status']} |")
    (rep / "REPORT.md").write_text("\n".join(L) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
