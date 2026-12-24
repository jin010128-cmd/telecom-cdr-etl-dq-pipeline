#!/usr/bin/env bash
# 端到端测试：在临时目录用模拟数据跑完整管道，检查故障能否被质量规则发现、重跑是否幂等
set -Eeuo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"; SAMPLE="$WORK/sample"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/repo"
(cd "$REPO" && tar --exclude=.git --exclude=./data --exclude=./logs --exclude=./reports --exclude=./state -cf - .) | (cd "$WORK/repo" && tar -xf -)
cd "$WORK/repo"
export EXPECTED_SQUARES=200

gen() { python3 tests/make_sample.py --date "$1" --squares 200 --out "$SAMPLE" --faults "${2:-}" >/dev/null; }
gen 2013-11-01; gen 2013-11-02; gen 2013-11-03 dup,negative; gen 2013-11-04
gen 2013-11-05 missing_interval,silent; gen 2013-11-06; gen 2013-11-07
gen 2013-11-08 drop50,garbage,oor,offday,conflict; gen 2013-11-09 dup_heavy; gen 2013-11-10 garbled

./run_pipeline.sh --start 2013-11-01 --end 2013-11-08 --source "local:$SAMPLE" >/dev/null 2>&1
set +e; ./run_pipeline.sh --next --source "local:$SAMPLE" >/dev/null 2>&1; rc=$?; set -e
set +e; ./run_pipeline.sh --date 2013-11-10 --source "local:$SAMPLE" >/dev/null 2>&1; rc10=$?; set -e
cp reports/daily_kpi.csv "$WORK/kpi_before.csv"
./run_pipeline.sh --date 2013-11-03 --source "local:$SAMPLE" >/dev/null 2>&1     # 补跑历史日期

python3 - "$rc" "$WORK/kpi_before.csv" "$rc10" <<'PY'
import csv, sys
rc, before, rc10 = int(sys.argv[1]), sys.argv[2], int(sys.argv[3])
R = lambda n: list(csv.DictReader(open(f"reports/{n}.csv", encoding="utf-8")))
st = {(r["date"], r["check_id"]): r["status"] for r in R("dq_results")}
val = {(r["date"], r["check_id"]): float(r["value"] or 0) for r in R("dq_results")}
anom = {(r["date"], r["type"]) for r in R("dq_anomalies")}
kpi = R("daily_kpi"); runs = R("run_history")
checks = [
    ("11-01 首日无基线，稳定性检查跳过", st[("2013-11-01", "C10")] == "SKIP"),
    ("11-02 正常日全部通过", all(st[("2013-11-02", c)] in ("PASS", "INFO") for c in
        ["C01","C02","C03","C04","C05","C06","C07","C08","C09","C10","C11"])),
    ("11-03 发现重复上报", st[("2013-11-03", "C05")] == "WARN"),
    ("11-03 发现负值", st[("2013-11-03", "C04")] == "WARN"),
    ("11-05 发现缺失时段", st[("2013-11-05", "C08")] == "WARN" and ("2013-11-05", "missing_interval") in anom),
    ("11-05 发现断报网格", st[("2013-11-05", "C09")] == "WARN" and ("2013-11-05", "silent_square") in anom),
    ("11-08 发现日量骤降", st[("2013-11-08", "C10")] == "WARN" and st[("2013-11-08", "C11")] == "WARN"),
    ("11-08 计出无法解析的行（少量，低于阈值不报警）", val[("2013-11-08", "C02")] > 0 and st[("2013-11-08", "C02")] == "PASS"),
    ("11-08 发现网格编号越界", st[("2013-11-08", "C03")] == "WARN"),
    ("11-08 计出跨日记录（少量，低于阈值不报警）", val[("2013-11-08", "C07")] > 0 and st[("2013-11-08", "C07")] == "PASS"),
    ("11-08 发现主键冲突", st[("2013-11-08", "C06")] == "WARN" and ("2013-11-08", "key_conflict") in anom),
    ("11-09 严重重复被阻断，退出码 5", rc == 5 and st[("2013-11-09", "C05")] == "FAIL"),
    ("11-09 业务指标未发布", "2013-11-09" not in {r["date"] for r in kpi}),
    ("11-10 上游格式变化（整份无法解析）被阻断", rc10 == 5 and st[("2013-11-10", "C02")] == "FAIL" and st[("2013-11-10", "C01")] == "FAIL"),
    ("11-10 业务指标未发布", "2013-11-10" not in {r["date"] for r in kpi}),
    ("水位线停在 11-08", open("state/watermark.txt").read().strip() == "2013-11-08"),
    ("补跑后日报行数不变、数值一致（幂等）", list(csv.DictReader(open(before))) == kpi),
    ("运行记录完整（11 次）", len(runs) == 11 and runs[8]["status"] == "BLOCKED" and runs[9]["status"] == "BLOCKED"),
]
bad = [n for n, ok in checks if not ok]
for n, ok in checks:
    print(("通过 " if ok else "失败 ") + n)
print(f"\n{len(checks) - len(bad)}/{len(checks)} 项通过")
sys.exit(1 if bad else 0)
PY
