# 安全与脱敏

## 1. 仓库里不会出现什么

| 类别 | 说明 | 处理 |
|---|---|---|
| 会话凭据 | Cookie、`Authorization`、`clientToken`、任何 token | `api-trace-*.jsonl` 整目录被 `.gitignore` 排除；示例代码中一律留空或占位 |
| 题库与答案 | `paper.json` / `answers.json` / 备份目录 | 不进入版本库；截图使用**中性示例题** |
| 个人与设备信息 | 用户名、机器路径、考试/租户/用户 ID | 文档与代码中不出现；路径写作 `~/Library/Application Support/…` |
| 第三方客户端内部细节 | 反编译产物、完整接口清单与检测面分析（内部文档） | 不随仓库分发 |

## 2. 密钥存放

| 密钥 | 位置 |
|---|---|
| LLM API Key | **Keychain**（service `com.sxz.solver`），不写 UserDefaults |
| Bark 设备 Key | 同上 |
| 其他配置 | UserDefaults（无密钥） |

导出配置时默认剥离密钥。

## 3. 网络边界

- 只连接 **`127.0.0.1:<调试端口>`**（本机）与用户自填的 LLM / Bark 端点
- 不内置任何服务、不上报数据、不加载远程脚本
- `Info.plist` 仅放开 `NSAllowsLocalNetworking`（CDP 走 `http://127.0.0.1`）

## 4. 排障抓包的安全须知

设置 → 客户端 → 排障 →「记录考试接口请求」会把请求头（**含 Cookie**）、请求体、响应前 120 KB 写入
`~/Library/Application Support/SxzSolver/logs/api-trace-<date>.jsonl`。

- 仅本机、仅用于定位解析问题
- **分享日志前务必删除该文件**，或至少删掉 `headers.Cookie` / `Authorization` / `clientToken`
- 定位完建议关掉该开关

## 5. 漏洞反馈

个人项目，无公开披露流程。如果你在自用中发现越权、注入、凭据泄漏类问题，
请直接修或开 issue（不要在 issue 里贴真实 Cookie / Key）。
