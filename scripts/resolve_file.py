"""在 Dataverse 数据集的文件列表中找到某一天的文件，输出：文件ID 文件名 预期字节数。

文件列表只请求一次，缓存到 data/raw/_dataset_files.json。
"""
import json, os, sys, time, urllib.error, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CACHE = ROOT / "data" / "raw" / "_dataset_files.json"
URL = os.environ.get("DATAVERSE_URL", "https://dataverse.harvard.edu")
DOI = os.environ.get("DATASET_DOI", "doi:10.7910/DVN/EGZHFV")
UA = os.environ.get("HTTP_USER_AGENT", "Mozilla/5.0 (compatible; cdr-etl-pipeline/1.0)")


def fetch_file_list():
    if CACHE.exists():
        return json.loads(CACHE.read_text())
    api = f"{URL}/api/datasets/:persistentId/?persistentId={DOI}"
    # 带上明确的 User-Agent：部分站点会拒绝默认的 Python-urllib 请求头
    req = urllib.request.Request(api, headers={"User-Agent": UA, "Accept": "application/json"})
    for attempt in range(1, 4):
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                files = json.load(r)["data"]["latestVersion"]["files"]
            CACHE.parent.mkdir(parents=True, exist_ok=True)
            CACHE.write_text(json.dumps(files))
            return files
        except urllib.error.HTTPError as e:
            import re
            body = re.sub(r"<[^>]+>|\s+", " ", e.read()[:4000].decode("utf-8", "replace")).strip()[:400]
            print(f"获取文件列表失败（第 {attempt} 次）：HTTP {e.code}，响应：{body}", file=sys.stderr)
            time.sleep(10 * attempt)
        except Exception as e:  # 网络错误时重试
            print(f"获取文件列表失败（第 {attempt} 次）：{e}", file=sys.stderr)
            time.sleep(10 * attempt)
    sys.exit(1)


def main(day):
    for f in fetch_file_list():
        df = f.get("dataFile", {})
        name = df.get("originalFileName") or df.get("filename") or f.get("label", "")
        if day in name:
            size = df.get("originalFileSize") or df.get("filesize") or "NA"
            print(df["id"], name, size)
            return
    sys.exit(1)


if __name__ == "__main__":
    main(sys.argv[1])
