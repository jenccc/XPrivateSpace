# IGPrivateSpace 交接文件（版本 0.8.2）

> 用途：把本會話的設計與現況交接給新會話。**所有內容只到「本機編譯通過」，從未在真機執行過。**

---

## 1. 專案與建置

- 專案名稱：`IGPrivateSpace`（Dylix 本機專案）
- 產物：`DylixTweak.dylib` → `IGPrivateSpace_<版本>_iphoneos-arm64(.e).deb`
- 現行版本：**0.8.2**（control 檔）
- 建置設定：SDK `16.4`、deploymentTarget `15.0`、C++ `gnu++17`
- frameworks：`Foundation`、`UIKit`、`AVFoundation`、`CydiaSubstrate`
- 編譯來源：`Tweak.xm`、`IGPSMenu.m`、`IGPSAlbum.m`、`IGPSAlbumPager.m`、`IGPSRemoteAlbum.m`

### 已停用／死碼（仍在專案目錄，不參與編譯或無呼叫）
- `IGPSWrapPager.h/.m`（三頁輪替、可循環；因「取消循環」而移出 sources）
- `IGPSLocalAlbumViewController`（舊條列相簿，被 `IGPSAlbumViewController` 取代）
- `IGPSAlbumPreviewController`（分頁器取代）
- 舊 `IGPSRemoteAlbumViewController`（條列版，被 `IGPSRemoteGalleryViewController` 取代）

---

## 2. 入口與容器（`Tweak.xm`）

- 入口：**三指長按 1 秒**（`IGPSEntry`，掛在 key window，`cancelsTouchesInView=NO`）
- 流程：長按 → `IGPSLockViewController` 解鎖 → `IGPSWebViewController`
- 本機 SDK **沒有 WebKit 標頭與 .tbd**，因此全部以自宣告協議 + `NSClassFromString` 執行時取類別（`IGPSConfiguration`、`IGPSWebViewStub`、`IGPSDataStore` 等）
- 導航欄：左「關閉」、標題「私密空間」、右「選單」；`edgesForExtendedLayout = none`
- Toast：`flash:`，顯示在導航欄下方

### 隱私行為
- `WillResignActive` → 顯示**獨立 `UIWindow`**（`UIWindowLevelAlert + 1`）純黑遮蔽層（無文字）
- `DidEnterBackground` → 呼叫 `onClose` **直接關閉私密空間**
- `WebContent` 被終止 → toast 並重載

---

## 3. 圖片長按下載

- 原生手勢掛在 **`webView` 本身**（不是 scrollView），`delegate = self` 允許與 WKWebView 內建手勢同時辨識，`requiresExclusiveTouchType = NO`，`allowsLinkPreview = NO`
- 取圖：`elementFromPoint` 往上找 `IMG`；找不到改用**幾何搜尋**（`document.images` 中 rect 含該點、邊長 ≥20、面積最小者）
- 3 秒內同 URL 去重；`saveImageData:` 落盤 → 需要時自動上傳 → toast
- 診斷 toast（用來定位失敗層級）：
  - 「長按已觸發，但此處不是圖片（TAG:…）」
  - 「找不到圖片：命中 …，IMG n 個（mode）」
  - 「只支援 http(s) 圖片連結」
  - 「下載失敗：…」「已存到應用內：…」
- JS 路徑（`igpsDownload` messageHandler + `kIGPSUserScript`）仍存在，但**從未證實可用**
- 反藍／選取：`kIGPSMediaQuietScript`（documentStart）內含
  - `*{-webkit-tap-highlight-color:transparent}`
  - `body{user-select:none}`，例外保留 `input/textarea/[contenteditable]`
  - `::selection{background:transparent}`
  - `touchstart` 對圖片及最多 6 層祖先強制 inline `user-select/touch-callout:none`，350ms 後清 selection
  - **仍可能殘留 WebKit 原生文字互動藍框**（需 `isTextInteractionEnabled=NO` 或 swizzle）

---

## 4. 私密相簿（`IGPSAlbum.m`）

- 3 欄縮圖格；篩選「全部 / JPG / 影片」；月份 chips（`yyyy-MM`，可由檔名 epoch 推算）
- 上傳狀態角標（`IGPS.uploaded.files`，`IGPSMarkFileUploaded` / `IGPSUnmarkFilesUploaded`）
- 長按 → 多選 → 底部「全選／取消／刪除(N)」批次刪除（確認對話框、背景執行、進度 toast）
- 點擊 → `IGPSAlbumPagerViewController`
- 縮圖：`UIImage` 全解碼後重繪 + `NSCache`（無磁碟快取、無 ImageIO）
- 目錄：`Documents/<folderName>[/yyyy-MM]`，`folderName` 預設「IG下載」
- `scanAllFolders` 可掃 Documents 全域；`IGPSAlbumMigrateLegacyFolder()` 一次性搬移舊 `IGPrivateSpace/Images`
- 導航欄隱藏（相簿自繪頂部列）

---

## 5. 分頁器（`IGPSAlbumPager.m`）

- 左右三分之一點擊切換（手勢掛 `self.view`，`shouldReceiveTouch` 排除 `UIControl`；以 `contentOffset` 推算可見頁，避免「要點兩下」）
- 秒數選擇（0.5–10 秒）、幻燈片、**隨機**（真正重排 `paths`，保證與目前排列不同；關閉時還原 `originalPaths`）
- **循環已取消**：滑到第一張／最後一張停住、幻燈片到最後一張停止
- 影片以 `AVPlayer` + `AVPlayerLayer` 播本機檔案（無播放控制列）

---

## 6. WebDAV（`IGPSMenu.m` / `IGPSRemoteAlbum.m`）

- 設定頁：伺服器／帳號／密碼／遠端目錄（存 `NSUserDefaults`，**密碼明文**）
- `IGPSSettings.shared`：`folderName`、`autoMonthFolder`、`scanAllFolders`、`autoUploadMode`(0/1/2)、`uploadOnNewFile`、`deleteAfterUpload`、`remotePath`、三個 toast 開關
- 上傳：`MKCOL` → `IGPSFetchRemoteFileInfo`（PROPFIND 取 `href` + `getcontentlength`）→ **缺檔或大小不同才 PUT**
- 雲端相簿：3 欄格狀、全部/JPG/影片、**縮圖磁碟快取**（`Caches/IGPSRemoteThumbs`）、點擊先把缺的檔案下載到 `tmp/IGPSRemotePlayback` 再開分頁器、長按多選 → `DELETE`
- 已知限制：`PROPFIND` 只 Depth 1；自簽 https 失敗；刪除雲端目前**無 UI 入口**

---

## 7. 右上「選單」內容

`私密相簿` / `WebDAV 上傳備份設定` / `WebDAV 相簿` / `增量上傳` / `解鎖方式` / `清除資料` / `取消`

「解鎖方式」sheet：
- `✓ 使用數字密碼`（雙欄位確認、≥4 位）→ `mode=0`、清手勢
- `✓ 啟用手勢` → `mode=1`、清兩種雜湊 → 提示下次進入時畫兩次設定
- `重設數字密碼` / `重洗手勢`
- `✓ 臨時工作階段（關閉即失效）` → 切 `IGPS.temporaryStore`（預設持久保存）

> 「刪除本機」「雲端移除」曾存在，已從選單移除（`IGPSDeleteAllLocalFilesFrom` / `IGPSDeleteAllRemoteFilesFrom` 仍在 dylib 內）

---

## 8. 鎖定頁（`IGPSLockViewController`）

- 無標題；副標「登入狀態（cookie）保存在本 App 容器內」
- 數字密碼 ≥4 位；九宮格 **≥3 點**、設定需二次確認（`pendingPattern`）
- 二擇一由 `IGPS.unlockMode`（0=密碼、1=手勢）決定，設定成功時清掉另一種雜湊
- 未設定任何方式 → 顯示提示並 0.6 秒後自動進入（由選單設定）
- 雜湊：`IGPSHashText`（加鹽 SHA-256），存 `NSUserDefaults`（`IGPS.passcodeHash` / `IGPS.patternHash`）

### 儲存體
- 預設 **持久**（`WKWebsiteDataStore.defaultDataStore`），可在選單切「臨時」
- 「清除資料」= `removeDataOfTypes:` 全類型 → 重載首頁（等於登出）

---

## 9. 未完成與已知缺陷

1. **過濾 plist（Bundles）未設定** → tweak 不會注入任何 App（最關鍵未完成項）
2. **全程未在真機驗證**（每次建置 `runtimeValidated: false`）
3. 「啟用手勢」不能在選單內直接繪製，只能下次進入鎖定頁設定
4. 原生文字互動藍框可能殘留
5. WebDAV 密碼明文、Depth 1、自簽憑證失敗、刪除遠端無入口
6. 相簿縮圖快取無上限／無清理；影片播放器每次重建（進度歸零）
7. JS 的 `igpsDownload` 通道從未證實
8. `IGPSAlbumPagerViewController` 洗牌後索引顯示為新位置（刻意）

---

## 10. 建議下一步（依重要性）

1. 在專案設定把 Bundles 設為 `com.burbn.instagram`（或要測的宿主），安裝 0.8.2 實機驗證「三指長按 → 解鎖 → 私密空間」是否成立
2. 依實機 toast 回報修正下載／藍框問題
3. WebDAV 設定頁補上 UI（資料夾名稱、月份分類、自動上傳模式、提示開關）
4. 縮圖快取上限與過期清理
5. 若需要「循環」或「選單內畫手勢」，再啟用 `IGPSWrapPager` 或新增設定頁類別
