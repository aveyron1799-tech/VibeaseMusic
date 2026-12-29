# Changelog

每个版本必须在此记录变更；发布流程会提取对应版本的段落，作为 GitHub Release
正文并渲染进 Sparkle appcast 的更新说明。Sections are the change categories
(`### Added / 新增`, `### Fixed / 修复`, `### Improved / 改进`); within each
section the English bullets come first, followed by their Simplified Chinese
counterparts. 段落格式：`## <版本号> - <日期>`，条目必须写成单行。

## Unreleased

### Added / 新增

- Immersive full screen (⇧⌘F, or the expand button on the now-playing page): fills every connected display with native-resolution artwork, extra-large synced lyrics and an artwork-derived ambient backdrop; controls appear on pointer movement, displays stay awake while music plays, Esc exits
- VS-16 Sampler Mode (⇧⌘E, or the sampler button on the player bar): an independent DAW-grade sampler and drum-machine window that converts the currently playing song into a sliceable waveform, with 64 pads, step sequencer, song arranger, real-time C++ DSP engine, offline mix/stems/MIDI export, microphone sampling, AKAI MPK mini 3 hardware integration, drag-in audio import, and a 3D vinyl record-crate sample library preserving song metadata and album art
- 全屏沉浸播放（⇧⌘F，或播放页右上角展开按钮）：铺满所有已连接的显示器，超清封面、超大同步歌词与取自封面的弥散背景；移动鼠标才浮现控制条，播放时阻止熄屏，按 Esc 退出
- VS-16 采样台模式（⇧⌘E，或播放条右侧采样按钮）：独立窗口的专业采样器与鼓机工作站，可将当前播放歌曲一键转为波形切片，集成 64 打击垫、步进音序器、多段编排、C++ 实时音频内核、混音/分轨/MIDI 导出、麦克风录音采样、AKAI MPK mini 3 真机适配、外部音频拖入与保留原曲信息的 3D 黑胶唱片箱采样库

### Fixed / 修复

- The whole interface dropped to about half its frame rate whenever music was playing with two displays connected — the menu bar pill's waveform re-rendered every frame, and AppKit re-snapshotted the status item for the second menu bar each time; all repeating playback indicators now run in Core Animation
- Synced lyrics stuttered on every line change because font size was animated inside a lazy stack, re-wrapping text each frame; lines are now laid out once and moved by render-server springs
- Opening/closing the now-playing page from the player-bar artwork felt slow and rough — the whole page was rebuilt and repositioned by SwiftUI on every frame; the page now slides as one already-composited layer driven by the render server, its colors are ready on the first frame, and the motion settles about 40% sooner
- "暂无歌词"/"纯音乐" sat at the middle of the window instead of the lyrics column; the note is now centered inside the lyrics area
- The lyrics and queue side panels looked washed out on the primary display because native clear glass renders far more transparent in an active window than on an inactive secondary display; both panels now share the same deterministic frosted surface on every display and window state
- Hovering over the lyrics or queue side panel could still trigger hover states (such as red play buttons on playlist cards) on the page underneath; both panels now isolate pointer hit-testing and block underlying shelf/grid hover reactions
- NetEase VIP accounts were routed to third-party sources on almost every song because the eapi request sent a mismatched iPhone User-Agent with a Windows PC header, triggering `-460` risk-control errors; track URL resolution now uses weapi with aligned desktop eapi headers so official VIP and lossless/Hi-Res streams play directly
- Unplayable tracks or playback failures now skip silently to the next song without popping up failure toast banners
- 接双显示器播放音乐时整个界面帧率减半的问题 —— 菜单栏胶囊的波形动画每帧重绘，AppKit 每次都要为另一块屏的菜单栏重新截图；所有循环播放指示动画改由 Core Animation 执行
- 歌词每次换行卡顿的问题 —— 旧实现在懒加载列表里对字号做动画，逐帧重新折行；现在每行只排版一次，位移由渲染服务端的弹簧动画完成
- 从播放条封面展开/收起播放页偏慢且不顺 —— 旧实现每帧都由 SwiftUI 在主线程重建并移动整页；现在整页作为一张合成好的图层由渲染服务端推动，第一帧就带好封面与背景色，动画收稳也快了约四成
- “暂无歌词 / 纯音乐”提示之前落在整个窗口正中，现在改为在右侧歌词区域内居中
- 歌词与播放队列侧栏在主显示器上的背景过于通透、文字容易被封面干扰 —— 两个面板统一改为与副显示器一致的磨砂玻璃背景，在各显示器与窗口状态下保持一致的可读性
- 鼠标悬停在歌词或播放队列面板上时，底层歌单卡片仍会弹出红色播放按钮的问题 —— 两个面板现已阻断指针穿透与底层卡片架/网格的悬停响应
- 网易云会员听歌几乎全部回退到第三方音源的问题 —— `eapi` 请求此前在 PC 请求头中携带了不匹配的 iPhone User-Agent，触发 `-460` 风控错误；现已改为优先通过 `weapi` 获取歌曲地址并修正 `eapi` 桌面端指纹，会员与无损/Hi-Res 官方音源可直接正常播放
- 遇到无法播放或加载失败的歌曲时不再弹出失败提示，直接静默跳过到下一首

### Improved / 改进

- The now-playing page is redesigned in the Clear Liquid Glass language shared with the player bar and menu bar player
- Smoother scrolling on Home, Explore and track lists: shelves are no longer rebuilt as they scroll in, and rows and cards passing under a resting pointer no longer start hover animations
- 沉浸式播放页按播放条、菜单栏播放器同一套透明液态玻璃语言重新设计
- 首页、精选与歌曲列表滚动更流畅：卡片架滚入时不再重建，滚动中从光标下掠过的行与卡片不再触发悬停动画

## 0.1.9 - 2026-08-17

### Fixed / 修复

- Scrolling long playlists could loop endlessly around the middle and never reach the bottom — caused by nested lazy stacks fighting over height estimation; list pages now use a plain outer container with lazy rows and fixed row heights (#3)
- The player bar and lyrics/queue panels now persist across page navigation instead of re-attaching per page (#4, contributed by @sld272)
- 长歌单滚动到中部时可能无限循环、无法到达底部的问题 —— 嵌套懒加载容器的高度估算互相干扰所致；列表页改为普通外层容器 + 懒加载行 + 固定行高（#3）
- 播放条与歌词/队列面板改为跨页面持久化，不再随页面切换重新挂载（#4，由 @sld272 贡献）

## 0.1.8 - 2026-08-17

### Added / 新增

- Desktop lyrics (LyricsX-style): a floating, always-on-top lyric line with translation, toggled from the player bar or Settings; draggable with center snapping, position persisted, excluded from screenshots, visible across all Spaces and full-screen apps
- 桌面歌词（LyricsX 风格）：悬浮置顶显示当前歌词与翻译，播放条或设置中开关；可拖动（带中线磁吸）、位置持久化、不出现在截图中、所有空间与全屏应用上可见

## 0.1.7 - 2026-08-16

### Fixed / 修复

- The like button in the player bar never actually rendered — the marquee title column pushed it out of the fixed-width section; it now always shows whenever a track is loaded
- 播放条的红心按钮此前从未真正显示（跑马灯标题列把它挤出了固定宽度区域）；现在只要有歌曲加载就始终显示

### Improved / 改进

- Release notes are now structured by change category with English and Chinese stacked under each section (GitHub Releases and Sparkle update notes)
- 更新说明改为按变更分类组织，每节内英文在上、中文在下（GitHub Release 与 Sparkle 更新弹窗同步生效）

## 0.1.6 - 2026-08-16

### Improved / 改进

- The "+" button next to Created Playlists now anchors to the trailing edge aligned with the playlist rows, independent of header text length in any language
- 「创建的歌单」的加号按钮改为尾部锚定并与歌单行右缘对齐，位置不再受各语言标题长度影响

## 0.1.5 - 2026-08-16

### Added / 新增

- Radar Playlists section on Home (Personal Radar / Chinese / Western / Japanese — personalized per account)
- English localization; the app follows the system language
- 首页「雷达歌单」专区（私人雷达 / 华语 / 欧美 / 日系，按账号个性化生成）
- 英文界面，App 跟随系统语言

### Fixed / 修复

- Cloud Disk always showed "no songs" — the real API nests song data under `privateCloud`/`simpleSong` and serves numeric quota fields, which broke decoding
- 音乐云盘始终显示「没有歌曲」的问题（真实接口把歌曲数据嵌在 `privateCloud`/`simpleSong` 里、容量字段为数字，导致解码失败）

## 0.1.4 - 2026-08-16

### Fixed / 修复

- New accounts (or accounts with little listening history) got a raw decoding error on the Daily Recommendations page because the API returns `data: null`; related endpoints (Personal FM, Heartbeat Mode, Cloud Disk) hardened the same way
- 新账号或听歌历史不足时，每日推荐接口返回空数据（`data: null`）导致页面报「数据解析失败」的问题；相关接口（私人漫游、心动模式、云盘）同步加固

### Improved / 改进

- Daily Recommendations now shows a friendly empty state, and decoding errors no longer surface raw error details to the user
- 每日推荐无数据时显示友好的空状态提示；解析错误不再向用户展示原始错误详情

## 0.1.3 - 2026-08-16

### Fixed / 修复

- "Play All" on a playlist failed silently (and the player bar never appeared) when every track was gray; it now matches the track list behavior and keeps gray tracks when unblocking is enabled (#1)
- 歌单「播放全部」在整单灰色歌曲时静默失败、播放条不出现的问题（现在与列表行为一致，解锁开启时保留灰色歌曲）（#1）

### Improved / 改进

- The player bar is now always visible with a placeholder idle state, removing the first-play layout jump (#1)
- 播放条改为常驻：未播放时显示占位状态，消除首次播放时的布局跳动，也不再遮挡列表底部（#1）

## 0.1.2 - 2026-08-16

### Improved / 改进

- The window toolbar (sidebar toggle, page title, search field) is hidden while the immersive now-playing page is open
- Tightened the sidebar's leading insets for a more compact navigation and playlist list
- 沉浸播放页打开时隐藏窗口工具栏（侧边栏折叠按钮、页面标题与搜索框不再露出）
- 收紧侧边栏行的左侧留白，导航与歌单列表更紧凑

## 0.1.1 - 2026-08-16

### Fixed / 修复

- Switching back to Home from other pages jittered the sidebar and flashed skeletons (Home and Explore page state is now kept across sidebar switches, no reloading)
- 从每日推荐等页面切回推荐时，侧边栏抖动、首页闪骨架屏的问题（首页与精选的页面状态现在跨切换保留，不再重复加载）

## 0.1.0 - 2026-08-16

### Added / 新增

- First public release
- QR code login with locally persisted, auto-refreshed cookies
- Home: daily recommendations, Personal FM, Heartbeat Mode, recommended playlists, charts, new albums, recommended artists
- Explore: category playlists with infinite scrolling
- Playback: Standard to Hi-Res quality, shuffle / repeat, play queue, gray track detection with third-party source unblocking
- Immersive now-playing page: artwork-tinted gradient backdrop with large synced lyrics
- Library: liked songs, playlists, albums, artists, recently played, cloud disk
- Search: aggregate / songs / artists / albums / playlists
- System integration: media keys, Control Center Now Playing, scrobbling
- Built-in Sparkle automatic updates
- 首个公开版本
- 扫码登录，Cookie 本地持久化、自动续期
- 推荐页：每日推荐、私人漫游、心动模式、推荐歌单、排行榜、新碟上架、推荐歌手
- 精选页：分类歌单无限滚动
- 播放：标准 ~ Hi-Res 音质、随机 / 循环、播放队列、灰色歌曲识别与第三方音源解锁
- 沉浸播放页：封面取色渐变背景、大字同步歌词
- 音乐库：喜欢的音乐、歌单、专辑、歌手、最近播放、音乐云盘
- 搜索：综合 / 单曲 / 歌手 / 专辑 / 歌单
- 系统集成：媒体键、控制中心 Now Playing、听歌打卡
- 内置 Sparkle 自动更新
