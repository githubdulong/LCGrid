# LCGrid

LiveContainer 的 App 排列插件：把 App 列表换成 1–6 列网格，杀后台重进秒加载，搜索、滚动、回弹都按原生手感做。

A LiveContainer plugin that turns the app list into a 1–6 column grid, loads instantly after a force-quit, and keeps search, scrolling and bounce behaving like the stock list.

## 功能 / Features

- **1–6 列自由切换**：1 列 = 原版布局（插件不接管），2 列 = 横向卡片（图标 + 名称 + 版本，卡片底色取图标色，明亮/暗黑都适配），3–6 列 = iOS 主屏风格（图标 + 下方名称）。默认 2 列。
  **1–6 columns**: 1 = stock layout (plugin stays out of the way), 2 = horizontal cards (icon + name + version, card color sampled from the icon, works in light and dark mode), 3–6 = iOS Home Screen style (icon + name below). Default is 2.
- **杀后台秒加载**：列数设置和 App 列表落盘缓存，启动先读缓存立即上屏，改设置才更新缓存；图标有磁盘预解码缓存，首帧就是真图标，没有占位闪烁。真扫描在后台延迟刷新，不阻塞首屏。
  **Instant cold launch**: column setting and app list are cached on disk and shown immediately on launch; the cache only updates when you change a setting. Icons have a pre-decoded disk cache, so the first frame already shows real icons with no placeholder flash. The real scan refreshes in the background without blocking the first screen.
- **原生式搜索**：搜索框默认隐藏，下拉展开；往上滚先收起搜索栏、卡片不动，收完才滚卡片；点搜索框上移到顶部并弹出键盘，带 X 关闭；收键盘后页面自动靠上，不残留下拉量；无结果显示「无结果」。
  **Native-style search**: the search field is hidden by default and revealed by pulling down; scrolling up collapses the search bar first while cards stay put, then scrolls the cards; tapping search moves it to the top with the keyboard and an X to close; dismissing the keyboard settles the page back to the top; empty results show "No results".
- **原生滚动手感**：大标题和搜索框随内容上滑渐隐，卡片可滚到半透明顶栏/底栏下方；下拉回弹靠上，不停在空白区；横竖屏切换不卡死、不变形；其他 Tab 正常切换。
  **Native scrolling**: the large title and search field fade as you scroll, cards pass under the translucent top and bottom bars, pull-down bounces back to the top, rotation does not freeze or deform the grid, and other tabs keep switching normally.
- **原生长按菜单**：2–6 列长按卡片弹出原生菜单（Bundle ID、打开数据文件夹、启动、添加到主屏幕、设置、卸载），菜单直接取 LiveContainer 原生菜单对象，设置进的是原生 App 设置页，打开数据文件夹/启动/添加到主屏幕/卸载全是原生动作；取不到原生菜单就不弹，不自造替代。只改排版，原生功能全保留。
  **Native long-press menu**: long-pressing a card in 2–6 columns brings up the native menu (bundle ID, open data folder, launch, add to Home Screen, settings, uninstall), the menu is LiveContainer's own native menu object, Settings opens the native app settings page, and open-data-folder/launch/add-to-Home-Screen/uninstall are all native actions; if the native menu cannot be obtained, nothing is shown instead of a substitute. Only the layout changes, native features stay intact.
- **长按拖拽排序**：长按后拖动排序（原生 drag/drop，与长按菜单共存），顺序持久化保存，设置里可恢复默认排序。没有长按重命名。
  **Drag to reorder**: long-press and drag to reorder (native drag/drop, coexists with the long-press menu); the order persists and can be reset in settings. No long-press rename.
- **更换背景壁纸**：设置里选图作背景（带模糊），可移除，重启保留。
  **Wallpaper**: pick an image as the background (blurred) in settings, remove it anytime; it persists across launches.
- **新装 App 立即出现**：监听 App 目录变化，安装/卸载/覆盖装完成当场刷新列表，不用杀后台重进。
  **New installs appear immediately**: the app folder is watched, so installing, removing or overwriting an app refreshes the grid on the spot — no force-quit needed.
- **原生角标**：共享弯箭头、JIT 闪电、32 位、锁定角标按原生顺序、颜色与条件保留（1–2 列在名称后，同原生列表；3–6 列在图标右下，同原生网格）。
  **Native badges**: shared-app curved arrow, JIT bolt, 32-bit and locked badges are preserved with native order, colors and conditions (1–2 columns after the name like the native banner; 3–6 columns at the icon bottom-right like the native grid).
- **兼容 LCUpdateChecker**：装有 LCUpdateChecker 时，有更新的 App 图标右上角显示同款徽标：红圆白边感叹号，或按其设置显示版本号红胶囊；点徽标打开 LCUpdateChecker 原生菜单更新，数据实时同步。
  **LCUpdateChecker compatible**: with LCUpdateChecker installed, apps with an available update show the same badge at the icon's top-right: a red circle with a white exclamation mark, or a red version pill following its setting; tapping the badge opens LCUpdateChecker's native menu to update, kept in sync live.
- **隐藏 App 按原生显示**：严格隐藏开时解锁后才出现「隐藏的 App」区；关时未解锁显示骨架占位、点按解锁，计数三击解锁，解锁状态与原生共用。
  **Hidden apps follow stock behavior**: with strict hiding on, the Hidden Apps section appears only after unlocking; with it off, locked hidden apps show as skeletons and tapping unlocks, triple-tapping the counter also unlocks, and the unlocked state is shared with stock LiveContainer.
- 点卡片走 LiveContainer 原生启动方式打开 App；列表末尾（最后一个 App 下面）显示 App 总数，随列表滚动（未解锁不计隐藏 App，同原生）。
  Tapping a card launches the app through LiveContainer's native launch path; the count sits at the end of the list, below the last app, and scrolls with it (hidden apps excluded until unlocked, like stock).
- 只在 LiveContainer 本体进程工作，guest App / SideStore / 扩展里不装载。
  Runs only in the LiveContainer host process — never inside guest apps, SideStore, or extensions.

## 设置入口 / Settings

**长按「App」标题文字**弹出 LCGrid 设置（1 列原版布局时同样长按原生 App 标题呼出；上滑后的中央小标题也可以长按），触发时有一次震动反馈。设置窗是磨砂半透明卡片，尖角指向 App 标题并与卡片连成一体，明亮模式偏白、暗黑模式偏黑，底下内容隐约透出；弹出/收回是 iOS 弹簧动画，点窗外收回。设置里可以：

**Long-press the "App" title** to open LCGrid settings (in 1-column stock layout, long-press the stock App title the same way; the small centered title after scrolling up also works), with a haptic tap when it triggers. The settings card is frosted and translucent, its arrow points at the App title and is one piece with the card — whiter in light mode, darker in dark mode, with the content faintly showing through; it springs in and out with iOS-style animation and dismisses on an outside tap. In settings you can:

- 用分段控件选 1–6 列 / Pick 1–6 columns with the segmented control
- 更换 / 移除背景壁纸 / Change or remove the wallpaper
- 恢复默认排序 / Reset the app order

## 安装 / Install

1. 从 [Releases](https://github.com/githubdulong/LCGrid/releases) 下载 `LCGrid.dylib`。
   Download `LCGrid.dylib` from [Releases](https://github.com/githubdulong/LCGrid/releases).
2. 导入 LiveContainer 的 Tweaks（插件）目录。dylib 未签名，导入后在 LiveContainer 里点签名重签。
   Import it into LiveContainer's Tweaks folder. The dylib is unsigned — re-sign it inside LiveContainer after importing.
3. 打开 LiveContainer 的「Load Tweaks to Itself / 加载插件到自身」开关，杀后台重进即生效（默认 2 列）。
   Turn on LiveContainer's "Load Tweaks to Itself", then force-quit and reopen (2 columns by default).
4. 不要和别的排列/主题类插件叠装，叠装会冲突（本插件检测到其他覆盖层会自动让开）。
   Do not stack it with other layout/theme plugins; if another overlay is present, LCGrid steps aside automatically.

## 构建 / Build

需要 Mac + Xcode（iPhoneOS SDK）：

Requires a Mac with Xcode (iPhoneOS SDK):

```bash
./build.sh
```

产物 `LCGrid.dylib`（arm64，未签名）。也可以指定 SDK 路径：`IOS_SDK=/path/to/iPhoneOS.sdk ./build.sh`。

Produces `LCGrid.dylib` (arm64, unsigned). You can also point at an SDK: `IOS_SDK=/path/to/iPhoneOS.sdk ./build.sh`.

## 说明 / Notes

- 源码单文件 `LCGrid.m`，无第三方依赖。
  Single-file source `LCGrid.m`, no third-party dependencies.
- 缓存文件（设置/App 列表/图标/壁纸）存在 LiveContainer 的 Documents 目录下，删插件不影响 App 数据。
  Cache files (settings, app list, icons, wallpaper) live in LiveContainer's Documents folder; removing the plugin does not touch your app data.
