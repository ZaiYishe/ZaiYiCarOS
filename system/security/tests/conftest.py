"""测试环境：安全相关环境变量默认允许覆盖，避免影响存量用例。

生产环境必须移除该开关；这里仅用于把信任根、特征库等指向临时目录。
"""

import os

os.environ.setdefault("ZC_SECURITY_ALLOW_ENV_OVERRIDE", "1")
