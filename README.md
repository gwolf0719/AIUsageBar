# AIUsageBar

macOS 狀態列小工具：同時顯示 ChatGPT、Claude、Gemini 訂閱的**剩餘額度**與**距離重置的時間**，支援每家多個帳號。
額度工作台使用 Swift、AppKit 與 SwiftUI，沿用本機 CLI 登入。資源管理分頁可查看記憶體壓力、交換空間和磁碟餘量。選用的背景回收功能需要 Xcode Command Line Tools 提供的 Python 3.9 以上版本。

A macOS menu bar app showing remaining quota and reset times for ChatGPT (Codex CLI), Claude (Claude Code) and Gemini (Antigravity), with local resource monitoring and optional cleanup. No telemetry.

**首次使用**　從 [GitHub Releases](https://github.com/gwolf0719/AIUsageBar/releases/latest) 下載 DMG 或 ZIP。點選單列圖示，先在「資源管理」查看適用範圍。需要背景回收時，前往「設定」的資源管理區，按「啟用」及「確認啟用並檢查」。新安裝預設關閉自動回收。可隨時在同頁停用，已移除的暫存環境需要重新建立。

狀態列每家一欄：上排是品牌圖示＋最緊那個額度的剩餘百分比，下排是多久後重置。

- 剩餘不足 20%：上排反白。
- 抓不到新資料（未登入、離線、agy CLI 不可用）：整欄變淡，顯示上次紀錄；完全沒資料顯示 `—`。
- 點狀態列打開 AI 工作台：頂部一眼比較每家最緊的額度與狀態、下一次重置。各服務卡的 5 小時／每週並排呈現剩餘百分比、進度條、重置時間和倒數；其他帳號摘要可展開全部額度，切換按鈕直接可見。非即時數字灰色呈現、保留最後一次實測，不推估回滿。支援淺色／深色及小螢幕捲動。
- **多帳號**：卡片右上角的 ⋯ 選單可以「登入其他帳號」「切換到…」「移除帳號」。卡片下方「其他帳號」列出沒在使用的帳號：
  它們存下的登入還有效就查詢（標示資料時間），過期或已到重置時間則保留最後實測並標為非即時，重新查詢前不猜測回滿。
  按「切換」會先把目前帳號的登入存起來，再把選定帳號寫回 CLI；已經開著的 `codex` / `claude` 要重開才會換帳號。
  Antigravity 一律用官方 agy CLI 卡片；不再顯示舊桌面版入口。
- **Antigravity CLI（agy 1.5.22+）**：獨立使用官方 `agy usage --json`，顯示每個模型群組的 5 小時、每週剩餘額度與重置時間。官方停用的額度顯示「暫不適用」，不把空白重置時間推算成 100%。使用 `agy login --status` 在查詢前後核對 email。
  官方 CLI 尚無指定帳號查詢或 profile 切換指令：只保存各帳號最後成功的額度快照，非目前登入帳號標示非即時。手動切換開啟官方登出／登入流程，由使用者選擇 Google 帳號；不擷取或搬移金鑰、不在背景換帳號。當前帳號低於設定門檻（預設 20%）時發出本機通知（需允許通知），同一額度週期只提醒一次。
- 未登入時狀態列下排顯示「未登入」，卡片上出現「登入」按鈕：ChatGPT / Claude 會開終端機執行 `codex login` / `claude auth login`（在瀏覽器完成授權），Antigravity 會在 Terminal 開啟 agy 官方登入。之後 5 分鐘內每 15 秒自動檢查一次，登入完成就會更新。

## 資料來源

| 欄 | 登入狀態從哪裡讀 | 用量從哪裡查 |
|---|---|---|
| GPT | `~/.codex/auth.json`（Codex CLI） | `chatgpt.com/backend-api/wham/usage` |
| CL | 鑰匙圈 `Claude Code-credentials`，其次 `~/.claude/.credentials.json`（Claude Code CLI） | `api.anthropic.com/api/oauth/usage` |
| AGY | 官方 `agy login --status`（CLI 登入，與桌面版不同） | 官方 `agy usage --json` |

平常只讀不寫。例外是 Claude 使用中的帳號：鑰匙圈裡的 token 約 8 小時到期，過期時本工具會替它換新並寫回鑰匙圈
（跟 Claude Code 自己做的事一樣；換之前會先確認寫得回去，換到的新 token 先存檔再寫回，避免把 CLI 登出）。
Codex 與不在使用中的帳號不會換發，過期時開一次對應的 CLI 就會自動更新。除此之外，會寫入 CLI 登入位置的只有你按下「切換」的時候：
Codex 寫 `~/.codex/auth.json`，Claude 寫鑰匙圈並更新 `~/.claude.json` 的 `oauthAccount`（寫之前先備份）。

Codex / Claude 的登入副本存在 `~/Library/Application Support/AIUsageBar/accounts/`（權限 0600，跟 CLI 自己的 auth.json 同等級），
不會上傳到任何地方。移除帳號會刪掉副本。用量歷史仍會保留信箱與額度。切換前若無法保存目前登入或備份既有設定檔，會停止切換。

舊 Gemini CLI（`~/.gemini/oauth_creds.json`）這個帳號查配額會回 403 `SUBSCRIPTION_REQUIRED`，
實際額度掛在 Antigravity；現在只顯示官方 agy CLI 查詢的額度，不需要開啟 Antigravity 桌面版。

## 安裝

需要 macOS 14 以上。

**下載**：到 [Releases](https://github.com/gwolf0719/AIUsageBar/releases) 下載 `AIUsageBar-<版本>.dmg`，把 AIUsageBar 拖進「應用程式」。
安裝包採 ad-hoc 簽章，未經 Apple 公證，macOS 可能阻擋首次開啟。請先確認來源。可將同一版本的 DMG、ZIP 與 SHA256SUMS.txt 放在同一資料夾，在該處核對兩個檔案。若結果不符，請勿開啟。

```bash
shasum -a 256 -c SHA256SUMS.txt
```

**自己編譯**（只需要 Xcode Command Line Tools）：

```bash
./build.sh install
```

會編譯（Apple Silicon + Intel 通用版）、跑自我測試、安裝到 `~/Applications/AIUsageBar.app` 並啟動。
打包發布檔：`./release.sh 1.4.1` 產生 `build/AIUsageBar-1.4.1.dmg` 與 `.zip`。

## 設定 / Settings / 設定（1.4.1）

點選單列的 AIUsageBar，開啟第四個分頁「設定」。變更立即生效並保存在本機。

| 項目 | 行為與預設值 |
|---|---|
| 語言 | 跟隨系統，或指定繁體中文、English、日本語。系統偏好沒有支援語言時顯示英文。 |
| 登入時啟動 | 依 macOS 實際登記與允許狀態顯示。 |
| 自動更新 | 每 5、10、15 或 30 分鐘更新額度，預設 5 分鐘。服務限流會延後查詢。 |
| 選單列 | 至少保留一個服務。隱藏只改變顯示，工作台仍查詢所有服務。 |
| Antigravity 通知 | 可停用或選擇低於 10%、20%、30% 時提醒，預設開啟並使用 20%。需 macOS 允許通知。選單列低額度樣式固定為低於 20%。 |
| 背景自動回收 | 單獨啟用、更新或停用。排程固定每 5 分鐘檢查，與額度更新頻率無關。 |
| Godot 無視窗測試 | 背景回收啟用並更新後可單獨開啟。預設關閉，停用主排程會暫停並保留偏好。 |
| 重設偏好 | 確認後重設語言、更新頻率、選單列及提醒。保留帳號、記錄、登入啟動和背景回收設定。 |

**English** — Open the menu bar app and choose **Settings → Language → English**. Under **General**, choose whether to open at login. If approval is needed, use **System Settings → Login Items** and allow AIUsageBar to run in the background. Under **Resources**, automatic cleanup runs every five minutes even after you quit. It can permanently remove eligible temporary environments and caches. Disable it before uninstalling.

**日本語** — メニューバーから **設定 → 言語 → 日本語** を選びます。ログイン時の起動は「一般」で変更できます。許可待ちの場合はシステム設定のログイン項目で AIUsageBar のバックグラウンド実行を許可してください。「リソース管理」で自動整理を有効にすると、アプリ終了後も5分ごとに確認し、対象の一時環境やキャッシュを完全に削除する場合があります。アンインストール前に無効にしてください。

[設定畫面與偏好](Sources/Settings.swift)、[工作台入口](Sources/Dashboard.swift)、[更新與通知](Sources/App.swift)、[歷史訊息翻譯](Sources/LocalMessages.swift) 由 `--selftest` 檢查偏好保存、語系、通知鍵和登入項目。用 `--render-guard-demo build/demo -interfaceLanguage ja` 可離線檢查日文設定與資源管理，語言代碼亦可換成 `en`、`zh-Hant`。

### 登入時啟動

從「應用程式」打開 AIUsageBar，在「設定」的「一般」區開啟「登入時啟動」。macOS 會在你登入帳號後啟動選單列程式。背景回收另有獨立開關。

若顯示「待允許」，按旁邊的「系統設定」，在「登入項目」確認「在登入時打開」列有 AIUsageBar，並在下方「背景 App 活動」開啟 AIUsageBar，重新打開工作台即可讀取最新狀態。若不需要自動啟動，可按「取消登記」。找不到程式時，請先確認已將 App 從 DMG 複製到「應用程式」，再從安裝位置啟動。

登入設定由 [LoginItem.swift](Sources/LoginItem.swift) 統一向 macOS 讀取與更新。以下指令可檢查已安裝版本，安裝在系統應用程式目錄時請改用 `/Applications`。將 `status` 改為 `on` 或 `off` 可變更設定，只有達成指定狀態才回傳 0，開啟時待允許回傳 2，其他設定失敗回傳 1。

```sh
~/Applications/AIUsageBar.app/Contents/MacOS/AIUsageBar --login-item status
```

## 紀錄

`~/Library/Application Support/AIUsageBar/`

- `history.jsonl`：預設每 5 分鐘查一次（Claude 約 10 分鐘一次；被限流時會自動拉長間隔，最長一小時），數值有變動才追加一行（provider、方案、各視窗已用百分比與重置時間）。
- `last.json`：最近一次成功的結果，重啟或離線時先顯示這份。
- `accounts/accounts.json`：各帳號（不含 token）最後的數字；`accounts/<家>-<雜湊>.json`：Codex/Claude 的登入副本。
- `accounts/agy-accounts.json`、`accounts/agy-usage.json`：只保存追蹤 email 與官方 agy 額度快照（0600），沒有登入金鑰。

## 驗證用參數

```bash
build/AIUsageBar.app/Contents/MacOS/AIUsageBar --track-agy-accounts person@example.com work@example.com # 設定兩個追蹤帳號
build/AIUsageBar.app/Contents/MacOS/AIUsageBar --verify-agy build/agy-private # 只查 agy、保存快照並截圖；含真實帳號，不發布
build/AIUsageBar.app/Contents/MacOS/AIUsageBar --guard-status      # 唯讀檢查資源與排程狀態
build/AIUsageBar.app/Contents/MacOS/AIUsageBar --selftest          # 解析器自我測試（build.sh 每次都跑）
build/AIUsageBar.app/Contents/MacOS/AIUsageBar --dump              # 實際抓一次並印出
build/AIUsageBar.app/Contents/MacOS/AIUsageBar --snapshot out.png  # 輸出狀態列圖像
build/AIUsageBar.app/Contents/MacOS/AIUsageBar --render-dashboard out  # 儀表板截圖：out-light/-dark/-states/-short.png
build/AIUsageBar.app/Contents/MacOS/AIUsageBar --where             # 印出狀態列項目的螢幕位置
build/AIUsageBar.app/Contents/MacOS/AIUsageBar --terminal-test /tmp/x  # 用登入同一條路徑開終端機，只建立標記檔
build/AIUsageBar.app/Contents/MacOS/AIUsageBar --accounts-test     # 用暫存檔＋測試鑰匙圈項目演練切換帳號
```

## 看不到圖示？

瀏海機種選單列項目太多時，系統會把放不下的項目藏起來。本工具第一次啟動會預設排在靠右的位置；
仍看不到時按住 ⌘ 拖曳其他圖示移出選單列騰出空間，或用 `--where` 確認位置。

## 授權與商標

程式碼以 MIT 授權釋出（見 `LICENSE`）。品牌圖示取自 [Simple Icons](https://simpleicons.org)（CC0），
OpenAI、Claude、Gemini 的名稱與標誌屬於各自的公司，本專案與它們沒有關係。

## 參考

做法參考 [steipete/CodexBar](https://github.com/steipete/CodexBar) 的文件（端點與欄位），程式碼全部自行撰寫，沒有引用或呼叫外部程式碼。
這些都是各家未公開的內部端點，改版後可能失效；失效時儀表板會顯示 HTTP 狀態碼。


## 手動磁碟清理

工作台新增「磁碟清理」分頁。按掃描查看 Codex、Claude / Claude Code、Antigravity / Gemini、Orca 和其他已知 AI 工具資料夾的估計配置容量；不讀取檔案內容、不打額度 API、不上傳資料。掃描有筆數與時間限制；顯示「≥」代表下限而非完整占用量。硬連結去重，APFS 共享區塊、壓縮及未納入的路徑可能與 Finder 數字不同。

第一版僅允許精確白名單的獨立 Electron preload hash bytecode 快取，且需至少 30 天無讀寫、工具及 CLI 已停用、無開檔、單一連結、同一磁碟、路徑及檔案指紋未變；其他工作樹、登入資料、會話、索引快取、專案與建置備份一律唯讀。即使較大也不等於垃圾。Node 工作無法辨識歸屬時保守鎖定。預設不選任何檔案，掃描與再確認分開，只透過 macOS 原生垃圾桶搬移；清空垃圾桶前仍會占用磁碟。復原使用 macOS 回傳的實際垃圾桶位置，不覆寫已有檔案。紀錄只在本機，若搬移後紀錄無法落地，立即停止並保留目前的復原資訊；需重試保存，不清空垃圾桶或退出程式。若程序意外中斷且紀錄尚未保存，請從 Finder 垃圾桶手動復原。此分頁只移至垃圾桶。背景回收另有獨立規則。

`--cleanup-scan` 只做唯讀盤點；`--cleanup-test` 使用唯一暫存 fixture 與模擬垃圾桶；`--render-cleanup-demo <prefix>` 只畫假資料畫面。所有常規額度解析自測及清理 fixture 都由建置腳本執行。

## 資源管理與背景自動回收（1.4.1）

[背景工具](tools/resource_guard.py)使用獨立的使用者 LaunchAgent，每五分鐘執行一次，選單列 App 關閉時也能運作。原有的手動清理與垃圾桶復原流程保持不變。可在「資源管理」查看執行時間、略過原因與最近回收紀錄。按「重新整理」只會讀取狀態。開關集中在「設定」分頁，已安裝舊版排程時按「更新」確認套用新腳本。移除 App 前請先在同頁停用排程。

背景工具會在本機查核程序名稱、命令列、開啟檔案和相關環境變數。只針對符合專用標記或已啟用的 Godot 測試規則的程序讀取對應 Codex 任務紀錄末段，以確認是否結束。紀錄保存在個人 Application Support，內含待複查的程序識別資訊與任務代號，請勿公開。

| 功能 | 入口與條件 | 驗證 |
|---|---|---|
| 專用 QA 程序 | `reclaim_processes` 核對帳號、程序、啟動時間、`CODEX_THREAD_ID` 和本機任務結束事件。結束後靜置 30 分鐘，再經至少兩次取樣確認，僅發送 SIGTERM。 | `test_real_preview_exit_and_active_protection`、`test_android` |
| Godot 無視窗測試 | [設定與狀態](Sources/ResourceGuard.swift) → `godot-on` / `godot-off` → `godot_job` 和 `godot_activity` 辨識失去父程序且閒置的測試。 | `test_godot_arguments`、`test_godot_opt_in_and_history`、`test_godot_real_orphan`（需安裝 Godot） |
| 快取與環境 | `cycle` 在可用空間低於 10% 時檢查 Electron、npx 與 uv。 | `test_downloads`、`test_npx_only_known`、`test_uv_prune_fixture` |
| 安裝和紀錄 | [安裝工具](tools/install_guard.py)複製腳本到使用者的 Application Support，註冊 `local.aiusagebar.guard`。選單列程式與背景工具可獨立啟停。 | `launchctl print`、`status.json` |

Android 和遊戲預覽專用程序在啟動時單獨傳入 `AIUSAGEBAR_QA=exclusive`。支援 Android SDK Apple Silicon 無視窗模擬器（`-avd` 名稱以 QA 或 Test 結尾、`-no-window -no-snapshot`、`ANDROID_AVD_HOME` 設為專用臨時目錄如 `/tmp/acorn-tablet-qa.XXXXXX`），以及 `python3 -m http.server 8767 --bind 127.0.0.1 --directory app/src/main/assets/game` 這種遊戲預覽（埠可換）。有接手、分享或保留需求請勿標記，設定 `AIUSAGEBAR_KEEP=1` 也會排除。抽樣可能漏掉兩次之間的短連線。任務仍應在 `finally` 或 `trap` 關閉自己的資源並查證退出。缺少任務結束證據時保留。

**Godot**　先在「設定」啟用或更新背景回收，再開啟「回收閒置的 Godot 無視窗測試」。新安裝與既有使用者升級時預設關閉。開啟後，符合下列條件的 Codex 測試無須額外標記。需要保留的工作請在啟動時設定 `AIUSAGEBAR_KEEP=1`。

- 僅支援 `/Applications/Godot.app` 的 `--headless --fixed-fps N`，搭配 `--path` 或 `--main-pack`、`--script` 和 `--log-file`，可加 `--audio-driver Dummy`。腳本須為 tests 目錄直屬的 .gd，.log 位於同一目錄或其子目錄，兩者均為絕對路徑。保留編輯器、視窗遊戲、匯出及含其他參數的程序。
- 須能確認任務已結束至少 30 分鐘、腳本及日誌至少 30 分鐘未變動。程序須由 PID 1 接管、休眠、無終端機和子程序，獨占日誌，且未偵測到網路、Unix socket 或管線。約隔 5 分鐘再比對 CPU 累積時間、日誌和程序身分，送出 SIGTERM 前再次核對。無法確認就保留，無強制終止或刪除 Godot 專案檔案的動作。
- 「資源管理」與 `--guard-status` 顯示開關及待複查數量。回收紀錄表示已發出結束要求，程序仍可自行決定如何處理訊號。

背景回收會永久移除符合條件的暫存資料，日後可能需要連線重建。Electron 下載 ZIP 至少 30 天無讀寫。npx 暫存環境需符合固定目錄格式且套件清單和鎖檔至少 60 天無讀寫，透過 `npm cache npx rm` 指定完整鍵值。支援 `~/.local/bin/npm` 11 與 `/opt/homebrew/bin/uv` 0.6.14。uv 快取樹至少 12 小時未變動、無可辨識的使用程序、互動式 shell 或開檔時，才離線執行 `uv cache prune`。[此版本](https://github.com/astral-sh/uv/blob/0.6.14/crates/uv-cache/src/lib.rs#L374-L485)會移除整批快取環境及未引用的封存，請勿把專案存進工具快取區。忙碌時半小時後重試，正常執行後同一類別一天最多一次。排除專案 .venv、對話、容器與資料庫。

```sh
# 唯讀試掃和隔離測試
/usr/bin/python3 -I -B tools/resource_guard.py
/usr/bin/python3 -I -B tools/test_resource_guard.py -v
# 從原始碼管理排程，安裝後立即開始檢查
/usr/bin/python3 -I -B tools/install_guard.py enable
/usr/bin/python3 -I -B tools/install_guard.py status
# 需要時單獨切換 Godot 測試回收
/usr/bin/python3 -I -B tools/install_guard.py godot-on
/usr/bin/python3 -I -B tools/install_guard.py godot-off
# 如需停用
/usr/bin/python3 -I -B tools/install_guard.py disable
```

紀錄的 `disk` 是最近一次判定，`history` 保留近期操作，`term_sent` 代表已送出終止要求。容量為檔案配置量或執行期間的可用空間變化，受 APFS 共用區塊與其他程式寫入影響。
