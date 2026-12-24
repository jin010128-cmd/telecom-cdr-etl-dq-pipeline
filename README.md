# 通信话单日度 ETL 与数据质量监控管道

用 **Shell + SQL（DuckDB）+ Python** 搭建的日度数据管道：每天从公开数据源下载运营商话单汇总数据，经过原始层、清洗层、报表层三层处理，生成话务与流量日报，同时执行 11 项数据质量检查。结果由 **GitHub Actions 在 Linux 服务器上定时增量运行**，自动提交回仓库。

模拟的场景是运营商数据团队的日常工作：报表按统一口径按时产出；上游数据出问题时能被发现、能定位、不会污染下游；历史日期可以安全补跑。

## 数据

Telecom Italia 公开的米兰话单汇总数据（Telecom Italia Big Data Challenge，*Telecommunications – SMS, Call, Internet – MI*，Harvard Dataverse，doi:10.7910/DVN/EGZHFV，ODbL 1.0 许可）。

- 范围：2013-11-01 至 2014-01-01，每天一个文件
- 粒度：米兰 100 × 100 网格（约 235 米见方）× 10 分钟时段 × 对端国家码（Kaggle 镜像已汇总为 1 小时时段）
- 字段：网格编号、时段起点（UTC 毫秒时间戳）、国家码、短信收/发、通话收/发、上网流量（运营商按比例缩放后的活动量）；字段为空表示该时段没有这类活动

原始数据不入库，运行时下载。支持三种来源（`--source` 或环境变量 `PIPELINE_SOURCE`）：

| 来源 | 说明 |
|---|---|
| `dataverse` | 原始发布地址。Harvard Dataverse 会拒绝 GitHub Actions 等云服务器的访问（HTTP 403），适合在本地电脑运行 |
| `kaggle` | Kaggle 上的同一份数据镜像（`marcodena/mobile-phone-activity`，带表头 CSV），由 `scripts/kaggle_to_raw.py` 转换为原始格式后进入同一流程；需要 Kaggle API 凭证。定时任务使用这个来源 |
| `local:<目录>` | 读取本地已有文件，测试时使用 |仓库里的 `reports/` 是由管道生成的汇总报表，按 ODbL 许可同样开放。

## 运行结果（真实数据，2013-11-01 至 11-07）

由 GitHub Actions 在 Ubuntu 服务器上运行，数据来源为 Kaggle 镜像（按小时汇总）。

| 项目 | 结果 |
|---|---|
| 处理量 | 7 天共 1,509 万条记录，每天 183 万–242 万条，1 万个网格全部上报 |
| 单日耗时 | 下载、转换、四层 SQL、发布合计 6–8 秒 |
| 数据质量 | 7 天 × 11 项检查：首日无历史基线跳过 2 项，其余仅 1 项报警（见下），无阻断 |
| SQL 重构 | 同一天 230 万条数据，旧版 11.74 秒 → 重构后 2.76 秒（3 次中位数，提速 4.3 倍），三张报表输出逐行一致 |
| 业务观察 | 11 月 1 日（意大利万圣节假日）至周末，日通话量约 510 万–620 万；周一起回升到约 1,160 万–1,220 万，流量高峰由 18 点提前到 13 点 |

完整的质量矩阵、日度指标和图表见 [`reports/REPORT.md`](reports/REPORT.md)。

### 首次接入真实数据时发现并修复的问题

1. **数据源屏蔽云服务器**：Harvard Dataverse 对 GitHub Actions 的请求返回 HTTP 403（加浏览器请求头后仍被拒），判断为按服务器 IP 屏蔽。新增 Kaggle 镜像来源，用 `kaggle_to_raw.py` 把带表头的 CSV 转回原始格式，后续流程不变。
2. **取错文件，空数据被当作成功发布**：Kaggle 数据集里同一天有多份文件，第一次运行按日期匹配取到了另一张表，整份文件无法解析，清洗后为 0 行，但当时的规则只检查原始行数，当天被标记为成功（`run_history.csv` 第一条记录）。修复：文件名同时匹配表名和日期；格式转换失败直接报错；C01 改为检查有效记录数，C02 无法解析占比超过 5% 时阻断发布；测试中加入“上游格式变化”场景。
3. **数据粒度不同**：Kaggle 镜像已按小时汇总，每天 24 个时段而不是 144 个。时段数检查改为按数据来源设定，缺失时段明细按相应时段长度生成。
4. **假日效应造成的报警**：11 月 4 日（周一）流量比前 3 天均值高 31%，触发 C11。前 3 天是假日和周末，偏离来自日历而不是数据问题。改进方向：稳定性基线改为“前几周同一星期几”。

## 流程

```
Dataverse ──extract.sh──▶ data/raw/<日期>.txt        下载：重试、大小校验、自动解压、写完再改名
             01_stage   ▶ data/staging/<日期>.parquet 原始层：全部按字符串读入，保留脏数据
             02_clean   ▶ data/clean/<日期>.parquet   清洗层：类型转换、时区换算、去重、剔除无效记录
             03_report  ▶ 日报三张表                   报表层：一次扫描生成日度、小时、热点网格指标
             04_dq      ▶ 质量检查 11 项 + 异常明细
             dq_gate    ▶ 严重问题 → 阻断发布（退出码 5）
             publish    ▶ reports/*.csv               按日期幂等合并；记录运行历史
             水位线     ▶ state/watermark.txt          增量任务下次从这里继续
```

| 组件 | 说明 |
|---|---|
| `run_pipeline.sh` | 主入口：参数解析、`flock` 防重复运行、带时间戳的日志、逐步检查返回值、水位线管理、退出码约定 |
| `scripts/extract.sh` | 调用 Dataverse API 定位当天文件，`curl` 重试下载，校验文件大小，识别 zip/gzip，原子落盘 |
| `sql/01–04` | 四层 SQL；占位符由 `scripts/run_sql.py` 替换，逐条执行并打印耗时 |
| `scripts/publish.py` | 先删当天旧行再写入，重跑同一天结果不重复；被阻断的日期会撤下业务指标 |
| `scripts/make_report.py` | 生成 `reports/REPORT.md`：质量矩阵、近 7 天指标、趋势图、运行记录 |
| `.github/workflows/daily_sync.yml` | 每天定时运行 `--next`；也可手动输入日期区间补跑 |
| `crontab.example` | 在自有 Linux 服务器上用 cron 定时的写法 |

### 口径

- 时间：UTC 毫秒时间戳换算为米兰当地时间（Europe/Rome），日报只统计当地日期等于文件日期的记录
- 指标：空值按 0 计；负值视为无效，置为 0 并单独计数
- 去重：所有字段完全相同的记录只保留一条；主键（网格、时段、国家码）相同但数值不同的记录不擅自合并，报警交给上游核对

## 数据质量检查

| 编号 | 维度 | 检查 | 阈值 | 级别 |
|---|---|---|---|---|
| C01 | 完整性 | 当天有效记录数 | > 0 | 严重（阻断） |
| C02 | 有效性 | 无法解析的记录占比 | ≤ 0.1%；> 5% 阻断 | 警告 / 严重 |
| C03 | 有效性 | 网格编号越界 | = 0 | 警告 |
| C04 | 有效性 | 指标为负值 | = 0 | 警告 |
| C05 | 唯一性 | 完全重复记录占比 | ≤ 0.5%；> 5% 阻断 | 警告 / 严重 |
| C06 | 唯一性 | 主键冲突组数 | = 0 | 警告 |
| C07 | 一致性 | 当地日期与文件日期不一致的占比 | ≤ 1% | 警告 |
| C08 | 完整性 | 覆盖的 10 分钟时段数 | = 144 | 警告 |
| C09 | 完整性 | 上报网格覆盖率 | ≥ 99% | 警告 |
| C10 | 稳定性 | 有效记录数相对前 7 日均值 | ±30% | 警告 |
| C11 | 稳定性 | 流量总量相对前 7 日均值 | ±30% | 警告 |

警告级问题照常发布报表并在质量矩阵中标出；严重级问题阻断当天业务指标的发布，水位线不前进，等待排查。缺失时段、断报网格、主键冲突的具体对象写入 `reports/dq_anomalies.csv`。

## SQL 重构

`sql/legacy/report_legacy.sql` 是重构前的写法：视图直接建在原始文本上，每个指标一个子查询，小时曲线用相关子查询，网格排名用自连接计数。每次引用视图都会重新解析整份文本、重新清洗去重。

重构后：原始文本只解析一次，转成按网格排序的 Parquet 列存；清洗逻辑只写一处；报表层在一张临时表上一次扫描算出全部指标，排名改用窗口函数。

`scripts/benchmark.sh` 在同一天的数据上分别运行两种写法，记录耗时，并逐行核对三张报表输出完全一致。

## 测试

`tests/run_tests.sh` 用与原始数据同格式的模拟数据（`tests/make_sample.py`）跑完整流程，并在不同日期注入重复上报、负值、缺失时段、断报网格、日量骤降、乱码行、网格越界、跨日记录、主键冲突、严重重复、上游格式变化（整份文件无法解析）等故障，检查：

- 每类故障都被对应规则发现
- 严重重复、整份无法解析被阻断，退出码为 5，当天业务指标不发布，水位线不前进
- 补跑历史日期后日报行数和数值不变（幂等）

当前 18 项检查全部通过。

## 运行

```bash
pip install -r requirements.txt

./run_pipeline.sh --date 2013-11-01                       # 处理一天
./run_pipeline.sh --start 2013-11-01 --end 2013-11-07     # 处理区间
./run_pipeline.sh --next                                  # 增量：处理水位线的下一天
./run_pipeline.sh --date 2013-11-04 --keep-raw && ./scripts/benchmark.sh 2013-11-04   # 性能对比
bash tests/run_tests.sh                                   # 模拟数据端到端测试
```

退出码：0 成功；1 步骤失败；2 参数错误；3 已有任务在运行；5 严重质量问题，报表未发布。

在 Google Colab 中运行（Colab 本身是 Linux 环境）：先在 Colab 左侧“密钥”里添加 `KAGGLE_USERNAME` 和 `KAGGLE_KEY`，然后：

```python
import os
from google.colab import userdata
os.environ["KAGGLE_USERNAME"] = userdata.get("KAGGLE_USERNAME")
os.environ["KAGGLE_KEY"] = userdata.get("KAGGLE_KEY")
os.environ["PIPELINE_SOURCE"] = "kaggle"
```
```bash
!git clone https://github.com/jin010128-cmd/telecom-cdr-etl-dq-pipeline.git
%cd telecom-cdr-etl-dq-pipeline
!pip install -q -r requirements.txt
!bash run_pipeline.sh --start 2013-11-01 --end 2013-11-07
!cat reports/REPORT.md
```

GitHub Actions 定时任务需要在仓库 Settings → Secrets and variables → Actions 中添加同名的两个 Secret，并在 Settings → Actions → General 中把 Workflow permissions 设为 Read and write。

## 目录

```
├── run_pipeline.sh          主入口
├── config.sh                数据源、阈值等配置
├── crontab.example          cron 定时示例
├── scripts/                 下载、格式转换、SQL 执行、发布、报告、性能对比
├── sql/                     01 原始层 / 02 清洗层 / 03 报表层 / 04 质量检查；legacy/ 为重构前写法
├── tests/                   模拟数据生成与端到端测试
├── reports/                 管道生成的累计报表、质量结果、运行历史、REPORT.md
├── state/watermark.txt      增量水位线
└── .github/workflows/       定时同步与性能对比
```
