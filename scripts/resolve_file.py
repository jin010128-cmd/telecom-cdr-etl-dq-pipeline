"""在 Dataverse 数据集的文件列表中找到某一天的文件，输出：文件ID 文件名 预期字节数。

文件列表只请求一次，缓存到 data/raw/_dataset_files.json。
"""
import json, os, sys, time, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CACHE = ROOT / "data" / "raw" / "_dataset_files.json"
URL = os.environ.get("DATAVERSE_URL", "https://dataverse.harvard.edu")
DOI = os.environ.get("DATASET_DOI", "doi:10.7910/DVN/EGZHFV")


def fetch_file_list():
    if CACHE.exists():
        return json.loads(CACHE.read_text())
    api = f"{URL}/api/datasets/:persistentId/?persistentId={DOI}"
    for attempt in range(1, 4):
        try:
            with urllib.request.urlopen(api, timeout=60) as r:
                files = json.load(r)["data"]["latestVersion"]["files"]
            CACHE.parent.mkdir(parents=True, exist_ok=True)
            CACHE.write_text(json.dumps(files))
            return files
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
