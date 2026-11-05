import Foundation

/// 内置服务商预设：选一个就自动填好地址/路径/鉴权/模型
struct LLMProvider: Identifiable, Hashable {
    let id: String
    let name: String
    let baseURL: String
    let path: String
    let authStyle: AuthStyle
    let models: [String]
    let keyHint: String
    let needsKey: Bool
    /// 是否通常支持 GET {base}/models
    let supportsModelList: Bool

    static let all: [LLMProvider] = [
        LLMProvider(id: "deepseek", name: "DeepSeek 深度求索",
                    baseURL: "https://api.deepseek.com/v1",
                    path: "/chat/completions",
                    authStyle: .bearer,
                    // 2026-11 官方主模型；deepseek-chat / deepseek-reasoner 为旧名，仍保留可选
                    models: ["deepseek-flash", "deepseek-v4-pro", "deepseek-chat", "deepseek-reasoner"],
                    keyHint: "sk-...", needsKey: true, supportsModelList: true),

        LLMProvider(id: "dashscope", name: "阿里云通义千问",
                    baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
                    path: "/chat/completions",
                    authStyle: .bearer,
                    models: ["qwen-plus", "qwen-max", "qwen-turbo"],
                    keyHint: "sk-...", needsKey: true, supportsModelList: true),

        LLMProvider(id: "zhipu", name: "智谱 GLM",
                    baseURL: "https://open.bigmodel.cn/api/paas/v4",
                    path: "/chat/completions",
                    authStyle: .bearer,
                    models: ["glm-4-plus", "glm-4-air", "glm-4-flash"],
                    keyHint: "xxxxx.xxxxx", needsKey: true, supportsModelList: true),

        LLMProvider(id: "moonshot", name: "月之暗面 Kimi",
                    baseURL: "https://api.moonshot.cn/v1",
                    path: "/chat/completions",
                    authStyle: .bearer,
                    models: ["moonshot-v1-8k", "moonshot-v1-32k", "moonshot-v1-128k"],
                    keyHint: "sk-...", needsKey: true, supportsModelList: true),

        LLMProvider(id: "siliconflow", name: "硅基流动 SiliconFlow",
                    baseURL: "https://api.siliconflow.cn/v1",
                    path: "/chat/completions",
                    authStyle: .bearer,
                    models: ["deepseek-ai/DeepSeek-V3", "Qwen/Qwen2.5-72B-Instruct"],
                    keyHint: "sk-...", needsKey: true, supportsModelList: true),

        LLMProvider(id: "ollama", name: "本地 Ollama（免密钥）",
                    baseURL: "http://127.0.0.1:11434/v1",
                    path: "/chat/completions",
                    authStyle: .none,
                    models: ["qwen2.5:14b", "qwen2.5:7b", "deepseek-r1:14b", "llama3.1:8b"],
                    keyHint: "无需填写", needsKey: false, supportsModelList: true),

        LLMProvider(id: "custom", name: "自定义（OpenAI 兼容）",
                    baseURL: "",
                    path: "/chat/completions",
                    authStyle: .bearer,
                    models: [],
                    keyHint: "你的 Key", needsKey: true, supportsModelList: true),
    ]

    static func find(_ id: String) -> LLMProvider? {
        all.first { $0.id == id }
    }

    /// 根据当前 baseURL 反推是哪个服务商（老配置迁移用）
    static func guess(from baseURL: String) -> LLMProvider? {
        all.first { !$0.baseURL.isEmpty && baseURL.hasPrefix($0.baseURL) }
    }
}
