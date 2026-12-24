# 管道配置：所有脚本共用。可以用同名环境变量覆盖。
DATAVERSE_URL="${DATAVERSE_URL:-https://dataverse.harvard.edu}"
DATASET_DOI="${DATASET_DOI:-doi:10.7910/DVN/EGZHFV}"      # Telecom Italia「Telecommunications - SMS, Call, Internet - MI」
DATA_FIRST_DAY="${DATA_FIRST_DAY:-2013-11-01}"             # 数据集覆盖的第一天
DATA_LAST_DAY="${DATA_LAST_DAY:-2014-01-01}"               # 数据集覆盖的最后一天
EXPECTED_SQUARES="${EXPECTED_SQUARES:-10000}"              # 米兰网格数（100 x 100）

VOLUME_TOLERANCE="${VOLUME_TOLERANCE:-0.30}"               # 日量相对前 7 日均值的允许偏离
DOWNLOAD_RETRIES="${DOWNLOAD_RETRIES:-3}"
KAGGLE_DATASET="${KAGGLE_DATASET:-marcodena/mobile-phone-activity}"   # Kaggle 上的同一份米兰话单数据镜像
PIPELINE_SOURCE="${PIPELINE_SOURCE:-dataverse}"            # 默认数据来源：dataverse | kaggle | local:<目录>
# 每天应有的时段数 EXPECTED_INTERVALS：原始数据为 10 分钟粒度（144）；Kaggle 镜像已按小时汇总（24）
# 未显式设置时，由 run_pipeline.sh 按数据来源决定
