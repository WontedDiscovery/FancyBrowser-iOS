# 流光瀏覽器（FancyBrowser-iOS）

[![Build unsigned IPA](https://github.com/WontedDiscovery/FancyBrowser-iOS/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/WontedDiscovery/FancyBrowser-iOS/actions/workflows/build-ipa.yml)

原生 iOS 26 瀏覽器，SwiftUI + WKWebView，主打 Liquid Glass 形變過渡動畫。
顯示名「流光瀏覽器」，bundle id `com.wonteddiscovery.fancybrowser`，繁體中文介面。

## 功能

- 多分頁（每分頁獨立 WKWebView 保留狀態）、上一頁/下一頁（長按上一頁）/重新整理/停止
- 網址或 Google 搜尋輸入、即時建議（歷史/最愛篩選）
- 分享、加入我的最愛、歷史紀錄、頁面內尋找（原生 find navigator）
- 私密分頁（nonPersistent data store，不留歷史/Cookie）
- 桌面版網站切換（customUserAgent）
- 下載存到「文件/Downloads」，完成時 toast 提示（檔案 App 可見）
- 起始頁我的最愛預設空白，不預填任何網站

## 過渡動畫

1. 地址膠囊點按 → glassEffectID morph 展開成全寬搜尋欄，背景模糊、建議逐項 stagger 彈入
2. 分頁總覽：目前頁快照縮小成圓角卡片飛入網格，底部列形變成 ＋/搜尋・分頁數/完成；點卡片放大回全屏；卡片滑動旋轉飛出關閉、長按選單
3. 頁面選單從地址膠囊 gooey 形變展開，項目 stagger；遮罩關閉瞬間即不攔截觸控
4. 新分頁縮放＋模糊溶解進場；切換分頁橫向滑動＋視差＋微縮放；地址列左右滑切分頁（跟手＋橡皮筋）
5. 捲動時底部列縮成迷你膠囊，點按彈簧展開；捲回頂部自動展開
6. 載入進度是膠囊邊緣流光 shimmer＋漸層填充，完成時收束消失
7. 起始頁 MeshGradient 光暈緩慢流動；最愛圖示 stagger pop；所有按鈕 scale 回饋＋觸覺
8. 私密分頁整體深色玻璃色調 morph

## 建置

GitHub Actions（macos-26 / Xcode 26）用 swiftc 直接編譯 arm64 iOS 26，
打包 unsigned IPA 上傳到 GitHub Release，並附模擬器四種狀態截圖
（`-start` / `-tabs` / `-search` / `-menu` launch arguments）。

⚠️ IPA 未簽名，需用 AltStore / SideStore 等側載工具簽名安裝，需求 iOS 26 以上。
