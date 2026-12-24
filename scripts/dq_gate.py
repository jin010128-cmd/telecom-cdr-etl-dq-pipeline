"""读取当天的质量检查结果，输出严重级（critical）失败项的数量。"""
import csv, sys

with open(sys.argv[1], newline="", encoding="utf-8") as f:
    rows = list(csv.DictReader(f))
print(sum(1 for r in rows if r["status"] == "FAIL" and r["severity"] == "critical"))
