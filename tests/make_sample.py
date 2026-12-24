"""生成与原始数据同格式的模拟话单（制表符分隔、无表头、空值表示无活动），并可注入指定故障。

只用于测试管道逻辑，不代表真实数据。
用法：python tests/make_sample.py --date 2013-11-01 --squares 200 --out tests/sample --faults dup,negative
"""
import argparse, math, random
from datetime import datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

ROME = ZoneInfo("Europe/Rome")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--date", required=True); ap.add_argument("--squares", type=int, default=200)
    ap.add_argument("--out", required=True); ap.add_argument("--faults", default="")
    a = ap.parse_args(); faults = set(filter(None, a.faults.split(",")))
    rnd = random.Random(a.date)
    day = datetime.fromisoformat(a.date).replace(tzinfo=ROME)
    base = {s: rnd.lognormvariate(0, 0.8) for s in range(1, a.squares + 1)}
    silent = set(rnd.sample(sorted(base), 10)) if "silent" in faults else set()
    rows = []
    for k in range(144):
        t = day + timedelta(minutes=10 * k)
        if "missing_interval" in faults and t.hour == 3 and t.minute == 0:
            continue
        ms = int(t.astimezone(timezone.utc).timestamp() * 1000)
        diurnal = 0.35 + 0.65 * max(0.0, math.sin(math.pi * (t.hour + t.minute / 60 - 6) / 18))
        for s, b in base.items():
            if s in silent:
                continue
            v = lambda scale: round(b * diurnal * scale * rnd.uniform(0.7, 1.3), 6)
            rows.append([s, ms, 39, v(1.2), v(1.0), v(0.8), v(0.9), v(30)])
            if rnd.random() < 0.3:   # 国际通话/短信，流量为空
                cc = rnd.choice([33, 44, 49, 86, 355])
                rows.append([s, ms, cc, "", v(0.05), v(0.05), "", ""])
    if "drop50" in faults:
        rows = [r for r in rows if rnd.random() < 0.5]
    if "dup" in faults:
        rows += rnd.sample(rows, int(len(rows) * 0.02))
    if "dup_heavy" in faults:
        rows += rnd.sample(rows, int(len(rows) * 0.08))
    if "negative" in faults:
        for r in rnd.sample(rows, 5):
            r[7] = -abs(float(r[7] or 1))
    if "conflict" in faults:
        for r in rnd.sample([r for r in rows if r[2] == 39], 3):
            rows.append(r[:7] + [float(r[7]) * 2])
    if "oor" in faults:
        rows += [[99999, rows[0][1], 39, 1, 1, 1, 1, 1]] * 4
    if "offday" in faults:
        prev = int((day - timedelta(minutes=10)).astimezone(timezone.utc).timestamp() * 1000)
        rows += [[s, prev, 39, 1, 1, 1, 1, 5] for s in range(1, 101)]
    rnd.shuffle(rows)
    sep = "," if "garbled" in faults else "\t"   # 上游格式变化：分隔符变成逗号，整份文件无法解析
    lines = [sep.join("" if x == "" else str(x) for x in r) for r in rows]
    if "garbage" in faults:
        lines += ["corrupted line", "", "abc\tdef"]
    out = Path(a.out); out.mkdir(parents=True, exist_ok=True)
    (out / f"sms-call-internet-mi-{a.date}.txt").write_text("\n".join(lines) + "\n")
    print(f"{a.date}: {len(lines)} 行，故障={sorted(faults) or '无'}")


if __name__ == "__main__":
    main()
