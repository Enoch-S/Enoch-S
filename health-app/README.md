# 高棉语 + 英语 AI 问诊 App

用户下载 App、注册账号后，用高棉语或英语描述不舒服的症状，也可以拍照（皮疹、伤口、药盒等）。
AI 像医生问诊一样逐步追问细节，结合图片给出**初步评估**：可能是什么问题、紧急程度、在家怎么处理、
什么情况要尽快就医、该去哪类医疗机构。遇到危险信号（胸痛、呼吸困难等）会立刻提示去医院或拨打 119。

| 欢迎页 | 追问 + 快捷回复 | 请求拍照 |
|---|---|---|
| ![](docs/screenshots/welcome-km.png) | ![](docs/screenshots/chat-question-km.png) | ![](docs/screenshots/chat-photo-request-km.png) |

| 初步评估 | 问诊记录 | 紧急情况（英语） |
|---|---|---|
| ![](docs/screenshots/chat-assessment-km.png) | ![](docs/screenshots/home-history-km.png) | ![](docs/screenshots/chat-emergency-en.png) |

> 截图里带 `[សាកល្បង]` / `[Demo]` 的回复来自演示模式的固定脚本，不是真实 AI 的回答。

## 组成

```
health-app/
├── mobile/    手机 App：Expo (React Native) + TypeScript，一套代码同时出 Android 和 iOS
├── server/    后端：Node.js + Express + PostgreSQL，调用 Claude 视觉模型
└── docker-compose.yml   一条命令部署后端 + 数据库
```

- **账号**：手机号或邮箱 + 密码注册。柬埔寨本地写法（`012 345 678`）会自动存成 `+855…`。
- **问诊**：每轮回复是结构化的（提问 / 评估 / 紧急），App 据此显示快捷回复按钮、拍照提示和评估卡片。
- **图片**：手机端先压缩到 1568 像素以内再上传；服务器按文件内容校验格式，图片通过带签名的限时链接读取。
- **个人资料**：年龄、性别、慢性病、过敏、常用药，会作为背景信息发给 AI。
- **双语**：界面文案全部有高棉语和英语两套，AI 用用户发消息的语言回复。内置 Noto Sans Khmer 字体，各机型显示一致。
- **安全与成本**：登录限流、每人每天消息上限（默认 60 条）、用户之间数据隔离、App 内可删除问诊记录和整个账号。

## 用试用版 APK 快速体验

App 只是界面，问诊要连到后端才能用。试用时后端跑在你自己的电脑上，手机和电脑连同一个 Wi-Fi：

1. 电脑装好 [Docker Desktop](https://www.docker.com/products/docker-desktop/)，在 `health-app` 目录里运行：

   ```bash
   docker compose -f docker-compose.demo.yml up -d --build
   ```

   不需要任何配置。此时 AI 是**演示模式**（固定脚本回复，带 `[Demo]` 标记）。
   想体验真实 AI，在同目录新建 `.env` 文件写一行 `ANTHROPIC_API_KEY=你的key`，再运行一次上面的命令。
2. 查电脑的局域网 IP（Windows 在命令行运行 `ipconfig`，看"IPv4 地址"，形如 `192.168.1.20`）。
   如果手机连不上，检查 Windows 防火墙是否放行了 4000 端口。
3. 手机安装试用版 APK（需要允许"安装未知来源应用"），打开后点欢迎页底部的 **服务器设置**，
   填 `192.168.1.20:4000`（换成你的 IP），点"测试并保存"，显示已连接后返回注册即可。

## 本地运行

需要 Node.js 22+ 和 PostgreSQL 16（或用 Docker 起一个）。

### 1. 后端

```bash
cd server
npm install
cp .env.example .env
```

编辑 `.env`：填 `DATABASE_URL` 和 `JWT_SECRET`。还没有 Claude API key 时，把 `AI_MOCK=true` 打开，
后端会用固定脚本回复，可以先把整个流程走通。

```bash
npm run dev
```

### 2. 手机 App

```bash
cd mobile
npm install
cp .env.example .env
```

把 `.env` 里的 `EXPO_PUBLIC_API_URL` 改成**电脑的局域网地址**（例如 `http://192.168.1.20:4000`，
手机上的 `localhost` 指的是手机自己）。

```bash
npx expo start
```

手机装 Expo Go 扫码即可打开；按 `w` 可以在浏览器里预览。

### 3. 接入真实 AI

在 [console.anthropic.com](https://console.anthropic.com) 创建 API key，填到 `server/.env` 的
`ANTHROPIC_API_KEY`，把 `AI_MOCK` 改回 `false`，重启后端。

默认模型是 `claude-opus-5-5`（`AI_MODEL` 可改）。粗略估算，一次 5–8 轮、带 1–2 张照片的问诊大约
0.2–0.5 美元；这只是按公开单价的估算，实际以账单为准。想省钱可以把 `AI_MODEL` 改成
`claude-sonnet-5-5`（单价约一半）或把 `AI_EFFORT` 调到 `medium`，但医疗场景建议先对比回答质量再决定。

## 部署上线

### 后端

找一台云服务器（柬埔寨用户建议选新加坡机房），装好 Docker：

```bash
cp .env.example .env
```

填好 `.env` 里的三个值后：

```bash
docker compose up -d --build
```

然后在 4000 端口前面加一层 HTTPS（Caddy / nginx / 云厂商负载均衡）。**正式 App 必须走 HTTPS**，
iOS 和 Android 默认都会拦截明文 HTTP。记得定期备份 `pgdata` 和 `uploads` 两个数据卷。

### 打包 App 让用户下载

用 Expo 的云端打包服务 EAS，不需要自己装 Android Studio / Xcode：

1. 把 `mobile/app.config.ts` 里的 `com.example.healthaikh` 换成你自己的包名，App 名称和图标也在这里改。
2. 把 `mobile/eas.json` 里的 `https://api.example.com` 换成你的后端域名。
3. 打包：

```bash
cd mobile
npx eas-cli@latest build --platform android --profile preview
```

这会生成一个可以直接发给别人安装的**试用版** APK。上架商店用 `--profile production`，再用
`npx eas-cli@latest submit` 提交。上架 Google Play 需要开发者账号（一次性 25 美元），
App Store 需要 Apple 开发者账号（每年 99 美元）。

### 试用版和正式版的区别

试用版（`preview`）比正式版多两样东西，方便在后端地址还没定下来的时候测试：

- 欢迎页多一个"服务器设置"入口，可以在手机上填后端地址（比如电脑的局域网地址
  `http://192.168.1.20:4000`），点"测试并保存"会先检查能不能连上。
- 允许明文 HTTP，这样手机可以直接连局域网里没有 HTTPS 的电脑。

正式版（`production`）没有这个入口，后端地址固定为打包时写入的 `EXPO_PUBLIC_API_URL`，并且只允许 HTTPS。

不用 EAS、在自己电脑上打试用版 APK（需要 JDK 17+ 和 Android SDK）：

```bash
cd mobile
APP_VARIANT=trial npx expo prebuild --platform android
```

```bash
cd android
APP_VARIANT=trial EXPO_PUBLIC_ALLOW_SERVER_CHANGE=1 ./gradlew assembleRelease
```

APK 在 `mobile/android/app/build/outputs/apk/release/app-release.apk`。这样打出来的包用的是调试签名，
只适合试用；将来换成正式签名的版本时，手机上要先卸载试用版。

## 上线前必须处理的事

这套代码是可以跑通的完整 MVP，但医疗类 App 正式面向公众之前，下面几项不能跳过：

1. **高棉语校对**。界面文案（`mobile/src/lib/strings.ts`）是 AI 写的，需要请母语者逐条检查。
2. **医学审核**。请有执业资格的医生试用并审核 AI 的回答质量，尤其是紧急情况的判断；
   AI 的行为准则在 `server/src/ai/prompt.ts`，可以按医生意见调整。
3. **法规**。在柬埔寨提供健康咨询服务可能涉及卫生部门的许可和个人健康数据保护要求，建议咨询当地律师。
   两个应用商店对医疗健康类 App 也有额外审核要求，需要提供隐私政策页面。
4. **手机号验证**。目前注册不验证手机号是否真实，也没有"忘记密码"。上线前建议接入短信验证码服务。
5. **隐私政策和用户协议**。注册页现在只有三条简要说明，正式版需要完整文本。

## 测试

后端有 12 个集成测试，连真实的 PostgreSQL 跑完整流程（注册登录、多轮问诊、图片上传、
用户隔离、失败重试、每日上限、账号删除），AI 部分用固定脚本代替：

```bash
cd server
TEST_DATABASE_URL=postgres://health:health@localhost:5432/health_test npm test
```

注意：`TEST_DATABASE_URL` 指向的库会在测试开始时被清空，请用专门的测试库。

### 已验证和未验证的范围

- **已验证**：后端全部测试通过；App 的浏览器版本连着后端（演示模式）自动走完了
  注册 → 问诊 → 上传照片 → 评估 → 历史记录 → 资料 → 切换语言 → 紧急提示 → 登出登录 的全流程。
- **未验证**：真实 Claude 接口的调用（开发环境没有 API key，只做了类型检查）；
  真机上的 Android / iOS 表现（相机权限、键盘遮挡等）；`docker compose` 部署。这三项需要你在自己的环境里跑一遍。
