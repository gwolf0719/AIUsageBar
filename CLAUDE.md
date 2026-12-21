# AIUsageBar — 專案規則

macOS 狀態列工具，顯示 ChatGPT / Claude / Gemini 訂閱額度。說明見 `README.md`，目前狀態見 `HANDOFF.md`。

## 環境

- 只有 Command Line Tools（沒有 Xcode、沒有 XCTest）。建置與測試一律 `./build.sh`（`install` 參數會安裝並重啟）。
- `-swift-version 5`、目標 macOS 14+（`NSImage` 讀 SVG 需要 14）、ad-hoc 簽章。不加任何第三方依賴。

## 硬規則

- **只有一種情況換發 refresh token：使用中的 Claude 帳號已過期**（`ClaudeProvider.renew`，2026-11-24 使用者定案）。refresh token 會輪替，換發後舊的就失效，所以這條路的三道保護不可拿掉：換發前先試寫登入位置、新憑證先落地到 `claude-pending.json` 再寫回、同時間只跑一個並重讀。Codex、不在使用中的帳號副本一律不換發。
- **寫入 CLI 登入位置只有兩條路**：使用者按「切換」（`switchAccount`，寫之前先把目前登入存進 vault 並備份設定檔），以及上面那條換發後寫回。其他路徑一律只讀。
- 帳號副本只放 `~/Library/Application Support/AIUsageBar/accounts/`、權限 0600；`security -i` 一行約 4KB 上限，寫鑰匙圈前檢查長度並讀回比對。
- 公開 repo：截圖只能用 `--render-dashboard` 的 `-states.png`（全部假資料），不放含真實帳號的圖；截圖放 release 附件，不進 git。
- **不印出、不記錄任何 token**（`--dump`、紀錄檔、錯誤訊息都一樣）。
- 不呼叫、不內嵌外部專案的程式碼；只能參考文件自行實作。
- 「點此登入」只會開使用者看得到的終端機視窗跑寫死的登入指令；不在背景代跑登入、不碰瀏覽器。
- 自簽憑證只對 `127.0.0.1` 放行（`LocalhostTrust`），不可放寬。

## 驗證

- 改解析器：在 `Sources/SelfTest.swift` 補案例，`./build.sh` 會擋。
- 改帳號存取／切換／換發：`--accounts-test`（暫存檔＋測試用鑰匙圈項目，不碰真正的登入）。
- 改抓取：`--dump` 實跑。改狀態列外觀：`--snapshot x.png` 看圖。改儀表板：`--render-dashboard x` 看淺色／深色／異常狀態／螢幕太矮（應出現捲動）四張圖。改位置相關：`--where`。改登入流程：`--terminal-test <檔案>`（不會真的觸發登入）。
- 這台沒有螢幕錄製權限，`screencapture` 拍不到選單列內容，不要拿它當驗證。

## 地雷

- macOS 26 的狀態列項目由控制中心代管，`occlusionState` 一律回報不可見，不能用來判斷有沒有顯示；System Events 也抓不到 `menu bar 2`，無法用 AppleScript 模擬點擊。
- SwiftUI 不用 `@Observable`／`#Preview` 這類巨集，用 `ObservableObject`，避免依賴 Xcode 才有的巨集外掛。
- 儀表板截圖用離屏 `NSHostingView` + `cacheDisplay`，不要用 `ImageRenderer`（AppKit 底層的按鈕、勾選框畫不出來）。
- Antigravity 的 `GetUserStatus` 每個模型只給「目前卡住的那一格」（大多是 5 小時），看不到週額度；週額度要用 `RetrieveUserQuotaSummary`（群組 → buckets，`window` 為 `5h`／`weekly`）。舊版沒有這個介面時才退回逐模型的數字。
- Antigravity 回應是 protobuf 轉 JSON：`remainingFraction` 為 0 時欄位會消失，有 `resetTime` 沒有比例要當成用完。
- Antigravity 2.42 起本機服務只剩明文 HTTP（HTTPS 會被拒），而且只有一個埠認 CSRF 權杖、其餘回 401；所以每個埠 HTTPS、HTTP 都試（`GeminiProvider.baseURLs`），不要寫死協定或埠。
- Claude 的用量介面（`api/oauth/usage`）限流很嚴，429 的 `Retry-After` 是 0，不能照它重試。節流在 `QueryPacer`／`ClaudePacing`：成功後約 10 分鐘才再查、429 就加倍退避到一小時。驗證時每跑一次 `--dump` 或重啟 app 都會多打一次，短時間連跑幾次就會被擋，不要連續實跑。
