<p align="center">
  <img src="docs/banner.png" alt="Perspace — every desktop, its own workspace." width="100%">
</p>

<p align="center">
  <a href="README.md">English</a> · <b>繁體中文</b> · <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  <a href="https://github.com/ridemountainpig/perspace/releases"><img src="https://img.shields.io/badge/Download-Releases-F08A3C?style=for-the-badge&labelColor=1c1c1e&logoColor=white&logo=github" alt="Download"></a>
  <a href="https://perspace.app"><img src="https://img.shields.io/badge/Website-perspace.app-E8679A?style=for-the-badge&labelColor=1c1c1e&logoColor=white&logo=safari" alt="Website"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-E8796F?style=for-the-badge&labelColor=1c1c1e&logoColor=white&logo=apple" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?style=for-the-badge&labelColor=1c1c1e&logoColor=white&logo=swift" alt="Swift 5.9+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-E86AA6?style=for-the-badge&labelColor=1c1c1e&logo=data%3Aimage%2Fsvg%2Bxml%3Bbase64%2CPHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSIxNiIgaGVpZ2h0PSIxNiIgdmlld0JveD0iMCAwIDE2IDE2Ij48cGF0aCBmaWxsPSJ3aGl0ZSIgZD0iTTguNzUuNzVWMmguOTg1Yy4zMDQgMCAuNjAzLjA4Ljg2Ny4yMzFsMS4yOS43MzZjLjAzOC4wMjIuMDguMDMzLjEyNC4wMzNoMi4yMzRhLjc1Ljc1IDAgMCAxIDAgMS41aC0uNDI3bDIuMTExIDQuNjkyYS43NS43NSAwIDAgMS0uMTU0LjgzOGwtLjUzLS41My41MjkuNTMxLS4wMDEuMDAyLS4wMDIuMDAyLS4wMDYuMDA2LS4wMDYuMDA1LS4wMS4wMS0uMDQ1LjA0Yy0uMjEuMTc2LS40NDEuMzI3LS42ODYuNDVDMTQuNTU2IDEwLjc4IDEzLjg4IDExIDEzIDExYTQuNDk4IDQuNDk4IDAgMCAxLTIuMDIzLS40NTQgMy41NDQgMy41NDQgMCAwIDEtLjY4Ni0uNDVsLS4wNDUtLjA0LS4wMTYtLjAxNS0uMDA2LS4wMDYtLjAwNC0uMDA0di0uMDAxYS43NS43NSAwIDAgMS0uMTU0LS44MzhMMTIuMTc4IDQuNWgtLjE2MmMtLjMwNSAwLS42MDQtLjA3OS0uODY4LS4yMzFsLTEuMjktLjczNmEuMjQ1LjI0NSAwIDAgMC0uMTI0LS4wMzNIOC43NVYxM2gyLjVhLjc1Ljc1IDAgMCAxIDAgMS41aC02LjVhLjc1Ljc1IDAgMCAxIDAtMS41aDIuNVYzLjVoLS45ODRhLjI0NS4yNDUgMCAwIDAtLjEyNC4wMzNsLTEuMjg5LjczN2MtLjI2NS4xNS0uNTY0LjIzLS44NjkuMjNoLS4xNjJsMi4xMTIgNC42OTJhLjc1Ljc1IDAgMCAxLS4xNTQuODM4bC0uNTMtLjUzLjUyOS41MzEtLjAwMS4wMDItLjAwMi4wMDItLjAwNi4wMDYtLjAxNi4wMTUtLjA0NS4wNGMtLjIxLjE3Ni0uNDQxLjMyNy0uNjg2LjQ1QzQuNTU2IDEwLjc4IDMuODggMTEgMyAxMWE0LjQ5OCA0LjQ5OCAwIDAgMS0yLjAyMy0uNDU0IDMuNTQ0IDMuNTQ0IDAgMCAxLS42ODYtLjQ1bC0uMDQ1LS4wNC0uMDE2LS4wMTUtLjAwNi0uMDA2LS4wMDQtLjAwNHYtLjAwMWEuNzUuNzUgMCAwIDEtLjE1NC0uODM4TDIuMTc4IDQuNUgxLjc1YS43NS43NSAwIDAgMSAwLTEuNWgyLjIzNGEuMjQ5LjI0OSAwIDAgMCAuMTI1LS4wMzNsMS4yODgtLjczN2MuMjY1LS4xNS41NjQtLjIzLjg2OS0uMjNoLjk4NFYuNzVhLjc1Ljc1IDAgMCAxIDEuNSAwWm0yLjk0NSA4LjQ3N2MuMjg1LjEzNS43MTguMjczIDEuMzA1LjI3M3MxLjAyLS4xMzggMS4zMDUtLjI3M0wxMyA2LjMyN1ptLTEwIDBjLjI4NS4xMzUuNzE4LjI3MyAxLjMwNS4yNzNzMS4wMi0uMTM4IDEuMzA1LS4yNzNMMyA2LjMyN1oiLz48L3N2Zz4%3D" alt="GPL-3.0 License"></a>
</p>

**Perspace** 讓 macOS 的每個桌面（Space）都有自己的資料夾工作區。不用再跟會跳到其他桌面的 Finder 視窗搏鬥：每個桌面一個視窗，放著那份工作需要的資料夾，重新開機後也會原樣回來。

https://github.com/user-attachments/assets/52e700d9-e19e-4962-825c-d83ab07ba9e3

## 為什麼需要它

如果你習慣把工作分在不同桌面（一個寫程式、一個做設計、一個寫文件），Finder 會一直跟你作對：在這個桌面打開「下載項目」，可能會把你帶到另一個桌面；重新開機後，每個 Finder 視窗都得重新手動排一次。Perspace 把每個桌面當成一個工作區，讓資料夾留在它該在的地方。

## 功能

- **每個桌面都有自己的工作區。** 同一個工作區也可以用在好幾個桌面。每個工作區視窗把需要的資料夾放成分頁，有側邊欄、列表與圖示顯示、分割畫面和快速查看。資料夾分頁可以從右鍵選單，或直接拖到另一個工作區，移到別的工作區。
- **重新開機也記得。** 在某個桌面叫出工作區，分頁和捲動位置都還在，不用重新設定。（想要切過去就自動打開，可以在設定開啟「切到已設定的桌面時，自動打開工作區」。）
- **資料夾不會跳桌面。** 同一個資料夾可以在兩個工作區裡各開一個獨立的分頁。
- **指令面板。** 按 <kbd>⌘</kbd> <kbd>K</kbd> 打幾個字，就能跳到任何工作區的資料夾、找到這個工作區裡的檔案，或執行選單指令。
- **自己保持整齊。** 可以設定自動關閉 12 小時到 30 天沒用的資料夾（常用資料夾和畫面上的資料夾不會被關）。關掉的資料夾用 <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>T</kbd> 或 **工作區 › 最近關閉的資料夾** 就能回到原本的位置。
- **資料夾改名、搬家自動跟上。** 在 Finder 或其他地方把資料夾改名，或搬到同一顆磁碟的別處，所有工作區、常用資料夾和瀏覽記錄都會自動指向新位置。
- **完整的檔案管理。** 在背景拷貝和搬移（可看進度、可取消）、名稱衝突處理（保留兩者／取代／略過）、每個檔案動作都能還原和重做、壓縮與解壓縮、Finder 標籤、AirDrop 與分享、打開方式、在子資料夾中用 Spotlight 搜尋、外接硬碟與 iCloud 雲碟。
- **Little Perspace。** 在任何 App 按 <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>Space</kbd> 叫出浮動小視窗，看一眼資料夾、預覽或拖出檔案，按 <kbd>Esc</kbd> 就關掉。它不屬於任何工作區；想留下來的資料夾，按 <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>T</kbd> 就會在這個桌面的工作區打開。
- **暫存區。** 按 <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>S</kbd> 或拖到視窗右下角，就能從不同資料夾和工作區收集檔案。檔案會疊成一疊：拖曳整疊可以全部拖出，點一下可以展開清單，再一起移到這裡。Little Perspace 看到的是同一份。移動之前，檔案都留在原本的位置。
- **選單列一覽。** 看到所有工作區、各自綁定在哪個桌面、目前有沒有打開。
- **多語言介面**：繁體中文、English、简体中文、日本語。

## 系統需求

- 搭載 Apple silicon 的 Mac（Releases 的版本只支援 arm64）
- macOS 13 Ventura 或更新版本
- 自行建置：Xcode 15 以上，或 Command Line Tools（Swift 5.9 以上）

## 安裝

### 下載

到 [Releases](https://github.com/ridemountainpig/perspace/releases) 下載最新的 `Perspace-x.y.z.dmg`，打開後把 `Perspace.app` 拖到「應用程式」資料夾。

之後 Perspace 會自己更新：每天到 GitHub 檢查一次，也可以在選單列點「檢查更新…」立即檢查。

> [!NOTE]
> Releases 上的版本都經過 Developer ID 簽署並通過 Apple 公證，macOS 可以直接打開，不會跳出 Gatekeeper 警告。

### 從原始碼建置

```bash
git clone https://github.com/ridemountainpig/perspace.git
cd perspace
./scripts/make-app.sh
cp -R build/Perspace.app /Applications/
open /Applications/Perspace.app
```

更多開發相關說明請見[英文 README 的 Development 段落](README.md#development)。

## 開始使用

1. 啟動後，選單列會出現 Perspace 的圖示。
2. 在任一個桌面，從選單列選擇 **新增工作區…** 並取個名字（例如「開發」）。它會綁定到目前的桌面，側邊欄最上面固定著你的常用資料夾：所有工作區共用，每個工作區各自記得瀏覽到哪裡。
3. 按 <kbd>⌘</kbd> <kbd>T</kbd>（或側邊欄的 **+**）在「下載項目」開一個新的資料夾分頁，再從那裡點進去；也可以從 Finder 把資料夾拖到側邊欄。在資料夾上按右鍵選 **加入常用資料夾**，就會固定在每個工作區。
4. 切到另一個桌面時，Perspace 會問這個桌面要用哪個工作區。你可以選一個、建立新的，或選擇 **不要再問這個桌面**。同一個工作區可以同時用在好幾個桌面（例如兩個螢幕各一個）：資料夾共用，每個視窗各自記得瀏覽到哪裡。
5. 在歡迎導覽的最後一步打開 **登入時自動啟動**，或之後在 **管理工作區與設定…** › **一般設定** 裡打開。

之後每次切到某個桌面，它的工作區就會出現，重新開機後也一樣。

## 鍵盤快捷鍵

前四個在任何 App 裡都能用，也可以在管理視窗的「鍵盤快捷鍵」裡改成別的組合（例如 <kbd>⌥</kbd> <kbd>Space</kbd> 已被啟動器佔用時）。

| 動作 | 快捷鍵 |
| --- | --- |
| 叫出或收起這個桌面的工作區 | <kbd>⌥</kbd> <kbd>Space</kbd> |
| 選擇這個桌面要用的工作區 | <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>Space</kbd> |
| 管理工作區與設定 | <kbd>⇧</kbd> <kbd>⌥</kbd> <kbd>Space</kbd> |
| 打開或關閉 Little Perspace | <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>Space</kbd> |
| 上一頁／下一頁／上層資料夾 | <kbd>⌘</kbd> <kbd>[</kbd> · <kbd>⌘</kbd> <kbd>]</kbd> · <kbd>⌘</kbd> <kbd>↑</kbd> |
| 新增資料夾分頁／重新打開關閉的資料夾 | <kbd>⌘</kbd> <kbd>T</kbd> · <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>T</kbd> |
| 切到工作區的下一個／上一個資料夾 | <kbd>⌃</kbd> <kbd>Tab</kbd> · <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>Tab</kbd> |
| 切到第 1–9 個資料夾 | <kbd>⌘</kbd> <kbd>⌥</kbd> <kbd>1</kbd>…<kbd>9</kbd> |
| 指令面板：前往任何資料夾、工作區或檔案，或執行指令 | <kbd>⌘</kbd> <kbd>K</kbd> |
| 搜尋這個資料夾（包含子資料夾） | <kbd>⌘</kbd> <kbd>F</kbd> |
| 顯示或隱藏側邊欄 | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>S</kbd> |
| 還原／重做檔案動作 | <kbd>⌘</kbd> <kbd>Z</kbd> · <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>Z</kbd> |
| 把選取的項目加入暫存區 | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>S</kbd> |
| 用 AirDrop 傳送選取的項目 | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>R</kbd> |

用紅色按鈕關掉工作區後，它在那個桌面會保持關閉到下次重新開機；按 <kbd>⌥</kbd> <kbd>Space</kbd> 可以再叫出來。

## 權限

- **自動化（Finder）**：第一次選擇 **在 Finder 中開啟這個資料夾** 時，macOS 會詢問是否允許 Perspace 控制 Finder。允許後，Perspace 會在*目前的*桌面打開 Finder 視窗；如果拒絕，就改用一般的方式打開，可能會切換到其他桌面。
- **檔案與資料夾**：Perspace 第一次讀取「下載項目」、「文件」或「桌面」時，macOS 會詢問是否允許。

## 運作方式與限制

- Perspace 只用唯讀的私有 API 讀取桌面資訊，**不需要關閉 SIP**。如果某次 macOS 更新讓它讀不到桌面資訊，Perspace 不會當掉，而是改成手動模式：從選單列或用 <kbd>⌥</kbd> <kbd>Space</kbd> 選擇工作區。
- Perspace 不會移動視窗（新版 macOS 不允許），而是直接在你所在的桌面*建立*視窗。
- 在「指揮中心」刪除桌面後，它的工作區可能會被同一個位置的下一個桌面接手；可以從選單列重新綁定。
- 全螢幕 App 的桌面不會有工作區。
- 因為用到私有 API，Perspace 無法透過 Mac App Store 發佈。
- 工作區、分頁和綁定都存在 `~/Library/Application Support/Perspace/state.json`，刪掉它就會全部重設。

技術細節請見[英文 README 的 How it works 段落](README.md#how-it-works)。

## 參與貢獻

歡迎回報問題、協助翻譯和送 Pull Request。開始之前請先閱讀 [CONTRIBUTING.md](CONTRIBUTING.md)（英文）。

## 授權

Copyright © 2026 ridemountainpig.

Perspace 是自由軟體：你可以依照 [GNU 通用公眾授權條款第 3 版](LICENSE)或（依你的選擇）任何更新的版本，重新散布和修改它。發佈它是希望它有用，但不提供任何擔保；詳情請見授權條款。
