# 车机安全模块（system/security）

本目录是载异车机（CarOS）的唯一安全判定入口，负责：**应用包签名校验、安全策略拉取与验签、吊销判定、病毒扫描闸门、审计记录**。

> 设计原则：**默认拒绝、信任根离线分发、策略必须验签、吊销优先于签名有效**。

---

## 1. 文件与信任根

| 路径 | 作用 |
| --- | --- |
| `zcsecurity.py` | 全部安全逻辑（单文件，Python 3.8+，无第三方依赖） |
| `trust/vendor.pub` | 厂商 Ed25519 公钥（信任根），**只能离线拷贝更新** |

当前信任公钥指纹（`SHA-256(32 字节裸公钥)`）：

```
c436d906b48053c7ecb1bece3c5a473d85c14df4b3feb89a21f98cdeba0f6681
```

服务端私钥对应文件为 `new Offical web/src(fordevlop)/signing/keys/vendor.key`，**永不下发到车机**。

---

## 2. 密码学协议

- 算法：Ed25519（优先 `cryptography`；缺失时自动使用内置纯 Python 实现，可用 `ZC_SECURITY_PURE_PY=1` 强制）
- 规范化：`json.dumps(payload, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")`
- 域分离（防止跨用途重放）：

| 用途 | 签名输入 |
| --- | --- |
| 应用包 | `b"ZAIYI-ZUI-PACKAGE-v1\n"` + `manifest.json` 原始字节 |
| 策略/吊销 | `b"ZAIYI-SECURITY-POLICY-v1\n"` + 规范化 `payload` |
| 疫苗凭证 | `b"ZAIYI-VACCINE-v1\n"` + 规范化 `payload`（车机暂不消费） |

`key_id` 必须是信任根指纹，否则判为不可信（`untrusted` / `invalid`）。

---

## 3. 策略获取与验签

地址：`GET <base>/v1/policy`，`base` 由 `ZC_SECURITY_POLICY_URL` 覆盖，默认 `https://zaiyi.dpdns.org`。

判定顺序（`_verify_policy_envelope`）：

1. `alg == "Ed25519"`、`key_id == 信任根指纹`、`sig` 为标准 Base64
2. 用信任公钥验证 `POLICY_DOMAIN + canonical(payload)`
3. 结构校验：`schema == 1`、`levels` 为对象且每项 `allow` 为数组、`revoked` 为数组、`issued_at` 为合法 ISO-8601
4. 过期校验（`expires_at`）

通过后才原子写入本机缓存；**过期但签名有效的缓存仍会用于吊销判定**（吊销清单不因策略过期而丢失），策略新鲜度通过 `status()` 的 `policy_expired` 单独呈现。

### 防回滚

`refresh_policy()` 会比较新旧策略的 `issued_at`：**新策略早于本机已接受的策略时拒绝**（`policy-rollback`），防止中间人/缓存重放旧策略来"复活"已吊销应用。等值允许（同一秒内重复签发）。

---

## 4. 安装判定（`check_install`）

1. 等级校验（`low` / `medium` / `high` / `extreme`）
2. 包类型是否在策略 `allow` 白名单内
3. `zui` 包：
   - 先做路径安全校验：拒绝绝对路径、`..`、盘符、反斜杠、**重名条目**（zip confusable）
   - 校验 `manifest.sig` 的 `key_id` + 签名（签名覆盖 `manifest.json` 原始字节）
   - 逐文件核对 SHA-256：文件集合必须与清单**完全一致**（不多不少），哈希流式计算
   - `require_signature` 为真时，缺失/无效签名一律拒绝
4. 吊销判定（`_revoked_match`）：
   - 按 `app_id`（可带 `version`，`*` 表示全版本）
   - 按 `sha256`（**对所有包类型生效**，非 zui 包会现算文件哈希）
5. 病毒扫描闸门：`av.required` 与 `av.fail_closed`（默认 `high`/`extreme` 失败即拒绝）
6. 全过程写审计 `audit.jsonl`

**信任链顺序：策略 > 签名 > 吊销 > AV。** 签名有效但被吊销的包必须拒绝；策略缺失时回落内置基线，内置基线不含任何吊销项。

---

## 5. 配置项

| 环境变量 | 说明 |
| --- | --- |
| `ZC_SECURITY_POLICY_URL` | 策略服务基址，默认公网 HTTPS |
| `ZC_SECURITY_TRUST` | 信任公钥文件路径（默认本目录 `trust/vendor.pub`） |
| `ZC_SECURITY_STATE_DIR` | 状态目录（策略缓存、审计、扫描记录） |
| `ZC_SECURITY_CONFIG_DIR` | 配置文件目录 |
| `ZC_SECURITY_PURE_PY` | 置 1 时强制纯 Python Ed25519，便于排查环境问题 |

---

## 6. 威胁模型与已知边界

**能防住：**

- 篡改包内容、增删文件、伪造清单 → 签名/哈希校验失败
- 用别的密钥签名（含"同厂商不同用途"重放）→ `key_id` + 域分离拒绝
- 降级策略/重放旧策略以恢复已吊销应用 → `issued_at` 防回滚
- 已吊销应用换版本重装 → `app_id` 全版本吊销（`version: "*"`）
- 非 zui 格式绕过哈希吊销 → 全格式哈希计算
- 策略服务不可达 → 继续使用本机最后一份**签名有效**的策略（含吊销）

**不在防护范围（需运维配合）：**

- 服务端私钥泄露：攻击者可签出合法恶意包。私钥只存在服务器 `signing/keys/`，需离线备份与访问控制
- 系统时间被篡改：过期判断依赖本机时钟，车机应保证 RTC/NTP
- TLS 被彻底攻破：策略完整性仍由签名保证，但"最新性"依赖防回滚比较
- 策略过期过久：吊销新鲜度下降，应保证车机定期联网刷新
- 纯 Python Ed25519 性能较低，仅作兜底

---

## 7. 回归验证

修改本目录代码后，至少覆盖：

1. 生产签名包 → `analyze_package` 返回 `valid`
2. 篡改任意文件后 → `invalid`
3. 策略信封缺 `issued_at` / `revoked` 非数组 / `levels` 结构非法 → 拒绝
4. `issued_at` 更旧的策略 → `policy-rollback`
5. 过期但签名有效的缓存 → 仍返回 `signed` 且保留 `revoked`
6. 非 zui 包按 SHA-256 吊销 → `revoked`
7. 重名 zip 条目 → `tampered-archive`

---

## 8. 维护注意

- `trust/vendor.pub` 与桌面端 `Windows Version/app/security/vendor.pub`、服务端 `signing/keys/vendor.pub` 必须三者一致
- 更换厂商密钥属于破坏性变更：需要同时更新车机信任根、桌面端内置公钥并重新分发安装包
- 不要在本目录存放任何私钥或令牌
