# Argon（FancyBrowser-iOS）

[![Build unsigned IPA](https://github.com/WontedDiscovery/FancyBrowser-iOS/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/WontedDiscovery/FancyBrowser-iOS/actions/workflows/build-ipa.yml)

原生 iOS 26 瀏覽器，SwiftUI + WKWebView，主打 Liquid Glass 真形變過渡動畫。
顯示名「Argon」（原流光瀏覽器，2.0.2 改名；bundle id 不變可覆蓋安裝保留資料），bundle id `com.wonteddiscovery.fancybrowser`，繁體中文介面。版本 2.0.13。

## 功能

- 多分頁（每分頁獨立 WKWebView 保留狀態）、分頁群組、釘選、分頁搜尋、複製/關閉其他/關閉全部、最近關閉復原（toast + ⌘⇧T）
- 網址或搜尋輸入、7 種搜尋引擎（Google/DuckDuckGo/Bing/Yahoo/Ecosia/Kagi/自訂）、引擎即時建議（失敗退回本機歷史/最愛）、貼上並前往、QR Code 掃描
- 閱讀模式（正文萃取、護眼配色/字體/字級、中英朗讀+倍速+聲波視覺化）、閱讀列表（離線保存、未讀篩選）
- Element Zap 隱藏干擾元素（點選隱藏、記住該站規則、粒子消散）
- 內容封鎖（WKContentRuleList 廣告/追蹤器）、隱私報告（規則數/目前頁面追蹤器偵測/最常造訪網域）、HTTPS 優先升級、彈窗阻擋、一鍵清除網站資料
- 私密分頁（nonPersistent data store、不留歷史/Cookie、不外送 favicon、可選 Face ID 鎖）
- Safari 風格配色（乾淨淺/深跟隨系統、Safari 藍、私密深灰）、動態強度（極致/平衡/精簡）、尊重 Reduce Motion
- 書籤資料夾 + JSON 匯出、歷史搜尋 + 依時間範圍清除、最常造訪統計
- aA 頁面控制（縮放 50–300%、強制深色、頁面統計、單站 JS/內容封鎖開關）
- 匯出 PDF / Web Archive / 列印 / 分享；下載管理 + QuickLook 預覽
- Userscript/自訂 CSS 管理器、開發者工具（console 攔截、執行 JS、檢視原始碼）
- Chrome 擴充功能原型支援（2.0.9 引入，2.0.13 補 webNavigation 事件與 connectNative 形狀）：WKWebExtension 載入 MV3/MV2，從「檔案」匯入 .zip/.crx 或輸入 Chrome Web Store ID 安裝（驗證 ID/權限）；一般分頁執行、私密分頁不執行；sidePanel 為底部抽屜、popup/options 原生呈現、tabGroups 對映分頁群組、debugger CDP 子集（限授權群組、可停止、活動記錄）、診斷頁可複製診斷文字；panel 含載入/失敗可見狀態與重新載入，navigator.serviceWorker 相容 stub 涵蓋 panel 與其內嵌 frame。第三方擴充功能登入/配對相容性待實機驗證；Argon 不內建任何第三方擴充功能
- 鍵盤快捷鍵 ⌘T/W/L/R/F/[/]/⇧T/⇧P/D（iPad/外接鍵盤）
- 起始頁區塊可自訂（最愛/最常造訪/隱私報告/閱讀列表/最近關閉）；**最愛預設空白，絕不預填網站**
- 桌面版網站切換、頁面內尋找、下載存到「文件/Downloads」

## 過渡動畫

1. 地址膠囊點按 → glassEffectID morph 展開成全寬搜尋欄，背景模糊、建議逐項 stagger 彈入
2. 分頁總覽：目前頁快照縮小成圓角卡片飛入網格，底部列形變成 ＋/搜尋・分頁數/完成；點卡片放大回全屏；卡片滑動 3D 透視旋轉飛出關閉 + 粒子消散
3. 頁面選單從地址膠囊 gooey 形變展開，項目 stagger；遮罩關閉瞬間即不攔截觸控
4. 新分頁縮放＋模糊溶解進場；切換分頁橫向滑動＋視差＋微縮放；地址列左右滑切分頁（跟手＋橡皮筋）
5. 捲動時底部列縮成迷你膠囊，點按彈簧展開；捲回頂部自動展開
6. 載入進度是膠囊邊緣流光 shimmer＋漸層填充，完成時收束消失
7. 起始頁低調系統色光暈緩慢流動；最愛圖示 stagger pop；所有按鈕 scale 回饋＋觸覺
8. 私密分頁整體深色玻璃色調 morph；Zap 隱藏元素粒子爆發
9. 全部轉場可中斷（快速連點/中途反向不卡死、不留遮罩），動態強度三段可調，Reduce Motion 自動降級短淡化

## 建置

GitHub Actions（macos-26 / Xcode 26）用 swiftc 直接編譯 arm64 iOS 26，
打包 unsigned IPA 上傳到 GitHub Release，並附模擬器狀態截圖
（`-start` / `-tabs` / `-search` / `-menu`，另支援 `-private` / `-library` / `-history` / `-settings` / `-reader` / `-privacy` launch arguments）。

IPA 未簽名，需用 AltStore / SideStore 等側載工具簽名安裝，需求 iOS 26 以上。
