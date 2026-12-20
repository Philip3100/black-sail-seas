# 黑帆海域

海盗跑商 + 联机海域：纯静态单页（`index.html`）+ 轻量 Python 静态分发层（`app.py`）+ 云库函数（`docs/mp_v8x_cloud.sql`）。

- 线上试玩：https://black-sail-seas.app.workbuddy.host/?sharecode=TY4X7JVTGX
- 当前版本：**V98**（2026-12-20 **已上线**，线上 V98 + 云库 V98；24 个真实账号 / 3 队 / 327 事件未动）

## 目录

| 路径 | 说明 |
| --- | --- |
| `index.html` | 游戏本体（单文件，内联 CSS/JS；必须保留 CRLF 换行） |
| `app.py` | 静态分发：首页 no-store、白名单分发、gzip、WebP 缓存 7 天 |
| `audit.js` | 本地巡检（仅非线上域加载，327 项断言） |
| `sdk/workbuddy-cloud-sdk.js` | 同源云 SDK（账号 / 云存档 / RPC） |
| `*_bg.webp` | 12 张场景背景（919×1976，q80，合计约 2.7 MB） |
| `docs/mp_v8x_cloud.sql` | 各版本云端函数变更（当前库为 V89 业务函数 + V90 纯客户端字段 + V91 命名合规 `bs_name_check`/`bs_shop`/`bs_street` + V92 注册过滤 `bs_register`；V93–V95 纯客户端；**V96 云端 `bs_team_merge` + 并队 `bs_fight`；V97 云端 `bs_vevent` / `bs_skirmish` 事件战并队分账，均已在线执行**；**V98 云端 `bs_v98_*` 辅助函数 + 重写 `bs_foe_tier / bs_make_enemy / bs_gen_encounter / bs_encounter / bs_navycard_foe / bs_skirmish / bs_dispo / bs_world` + `bs_fight / bs_vevent / bs_raid` 锚点补丁，已于 2026-12-20 上线执行**） |

`.tmp_ref/`、`assets/`、旧 `*_bg.jpg` 已在 `.gitignore` 中排除（本地测试脚本 / 浏览器 profile / 美术原型）。

## 本地运行

```bash
python app.py        # http://127.0.0.1:3000
```

## V90 变更（2026-12-20）

- **性能**：12 张场景背景 JPG → WebP（q80），8.09 MB → 2.70 MB（省 67%）；版本串统一 `?v=90`；`app.py` 显式登记 `image/webp`。
- **首航任务（新号）**：① 酒馆后厨打工 → ② 市场买 1 件货 → ③ 另一港卖出 1 件货；完成 +100 金 + 10 声望。旧档自动视为已完成。
- **每日委托**：每天按日期确定性抽 3 条（全服同题）：打工 / 买入 / 卖出 / 航行抵港 / 打赢战斗；进度当日累计、手动领奖、每日 0 点刷新；随快照云端存档。

## V91 变更（2026-12-20 · 商业街命名合规）

- **为什么**：玩家自建店名 / 商品名属公屏 UGC，出现低俗、冒充官方、广告导流等名字有整站被拦截的风险。
- **客户端**（`modNameCheck`）：开张 / 改名 / 上架 / 云端三条入口先本地拦截，立即 toast，不发 RPC。
  - 店名 2–8 字、商品名 1–8 字（原 12→8）；至少含文字；禁网址、≥5 位数字、刷屏重复。
  - 词库 `MOD_WORDS` + `MOD_EN`：低俗辱骂 / 色情 / 赌博毒品暴恐 / 政治历史敏感 / 冒充官方（官方、旗舰、认证、客服…）/ 广告导流（微信、QQ、加群、代充、外挂…）。比对前做 NFKC、去零宽、去空格与常见标点，`傻.逼`、`傻 逼` 均命中。
- **服务端**（`docs/mp_v91_cloud.sql`，已热更）：新增 `bs_name_check(p_name,p_max,p_min)`；`bs_shop` 的 open/rename/add 调它兜底（直连 RPC 也拦）；`bs_street` 公屏返回前过滤违规店名/商品名，旧版 `snap.shop` 自愈同样校验。
- **存量清理**：`牛逼店` → `迪伦的小铺`（`牛逼`/`超牛逼` → `小玩意儿`/`精致小玩意儿`）；`黑帆海官方旗舰店` → `星瑶的小铺`；`墨竹君` 三件长句商品名改为 `竹编小船`/`旧航海图`/`船头护符`（库存、已售、价格不变）。
- 校验：本地 audit **321/321**（新增 `V91-1`）、`_v68` 14/14、`_v69` 16/16、longfuzz×3 `fails:[]`；线上真机新号冒烟：客户端拦 2 例、直连 RPC 拦店名 5 例 + 商品名 5 例 + 改名 2 例、合法开张上架各 1 例；测试号已清。

## V92 变更（2026-12-20 · 船长名合规过滤）

- **为什么**：船长名在排行榜、商业街、事件播报里都是公屏内容，V91 只拦了店名/商品名，注册昵称同词表补齐。
- **客户端**：`modNameCheck(raw,'captain')` 复用 V91 词表与归一规则；`cloudGateSubmit` 与本地 `gateSubmit` **只在注册分支**（`GATE_MODE==='reg'`）校验并采用 NFKC 归一后的名字，登录分支不拦（存量老号不会登不上）。船长名 1–12 字，至少含文字（纯数字/下划线拦截），全角字母会先归一再比对。提示占位符标明「不含违规词」。
- **服务端**（`docs/mp_v92_cloud.sql`，已热更）：`bs_register` 在字符集检查后追加「至少含文字」与 `bs_name_check(v_name,12,1)`，直连 RPC 同样拦截；`bs_login` 未改。
- **存量**：现有 20 个真人账号全部通过 `bs_name_check(name,12,1)`，无需改名（账号名是主键，也不应改）。
- 校验：本地 audit **322/322**（新增 `V92-1`）、定向 14/14 与 16/16、longfuzz×3 零失败；线上新号注册冒烟（客户端拦 + 直连 `bs_register` 拦）后按条件清理测试号。

## V93 变更（2026-12-20 · 事件体验 E1 降密度 + E3 选项明码标价）

- **为什么**：单机期遗留的「骑砍式优化」清单第 1 项。玩家反馈航行事件太密（90s 9–11 张）、选项只有动作看不到代价，选完才知道是坑。
- **E1 降密度**：`EVENT_MAX 12→8`、`EVENT_BASE_SEC 8→14`、`EVENT_SPREAD 2→1`（`EVENT_MIN 3 / JITTER .2 / REPEAT_CAP 2 / PULL_WAIT 4` 不变）。60s 航程随机 3–5 张、90s 随机 5–7 张（封顶 8），单张事件更有分量；保底业务卡（相遇 / 航线 NPC / 缉盗舰 / 猎人）的既有规则不变。
- **E3 明码标价（V94 已撤回，改为盲选）**：`eventCard` 的选项构造由 `O(t,k,dis)` 扩为 `O(t,k,dis,h)`，每个选项带定性代价/风险小字（如 `可能接战 · 胜有赏金`、`无风险 · 无收益`、`花 30 金 · 不战`、`多半放行 · 涨声望`、`接战 · 胜夺赏金 · 败被押`）；`renderSailing` 把每个选项包成 `.evopt`（按钮 + `.evtip` 小字），12 类随机事件 + 相遇 + 航线 NPC（商船/海盗/海军三档）+ 缉盗舰 + 悬赏猎人全部覆盖；不写精确公式、不剧透结算结果（CG6 盲选约束保留，选完仍先出「⚓ 结果」卡）。
- **范围**：纯客户端改动，无云端 SQL；联机事件战结算、组队并队等仍按既有云端逻辑。
- 校验：本地 audit **324/324**（新增 `V93-1`、`V93-2`；CG8 断言改为新常量与 60s 3–5 / 90s 5–7）、`_v68` 14/14、`_v69` 16/16、longfuzz×3 零失败；320/360/375/390 四视口布局探针按钮全部在视口内、无横向溢出；线上真机冒烟见发布记录。

## V94 变更（2026-12-20 · 撤回 E3 明码标价，保留 E1 降密度）

- **为什么**：玩家反馈事件选择就该有不确定性，不该在按钮下预告代价——「自己统计规律，多玩就知道怎么选」。V93 的 E3 选项小字（`evopt/evtip`）与 V93 的 E3 文案一并撤回，`index.html` 以 V92 备份为基线只重打 E1 常量；`audit.js` 撤回 V93-2，新增 `V94-1` 守住盲选（选项对象只有 `t/v/dis` 三键，无 `h`；`eventCard`/`renderSailing` 源码不含 `evtip/evopt/o.h`）。
- **保留**：E1 降密度（`EVENT_MAX 8 / EVENT_BASE_SEC 14 / EVENT_SPREAD 1`，60s 3–5 张、90s 5–7 张封顶 8）继续生效；V93 版本号记为已撤回的中间版。
- **范围**：纯客户端，无云端 SQL；`index.html` 467,232 B（crlf 7391 / loneLF 0）、gzip 约 155 KB。
- 校验：本地 audit **323/323**（`V94-1`）、`_v68` 14/14、`_v69` 16/16、longfuzz×3 零失败；320/360/375/390 四视口探针按钮全部在视口内、无横向溢出、事件卡无小字。

## V95 变更（2026-12-20 · 美术排版改版，本地已完成未上线）

- **7 张新底图**（按预览稿重生成，919×1976 WebP，冷蓝月夜 + 暖橙灯火，画面内不烘焙任何 UI）：`voyage / battle / jail / market / lobby / dock / tavern_bg.webp`；地牢改为牢内正常视角望向关死的铁栅栏门（门占中间一小块，大锁 + 铁链）。版本串统一 `?v=90 → ?v=95`。
- **底部合并「船长舱条」**（`#hud.capbar`，各屏同一条，固定在屏底 90.6% 起）：第一行 ⚔战力 / 兵 n/cap / 士气 / 耐久（各带细进度，低士气 / 半耐久转红），第二行 金币 / 粮食 / 体力 / 声望 / 悬赏 / 木材；取消旧右上悬浮小卡。点底条展开「船长舱」明细：新增顶部摘要块（综合战力公式、四项格子、兵力与招募、船与编制、士气与船体系数规则、资源、其他状态），下方保留原逐项明细；「退出登录」小标签移到明细标题右侧。
- **事件 / 战斗 / 地牢共用中间金框**（4.4%–91%，52%±）：航行事件 = 标签 + 标题 + 描述 + 选项按钮 + 倒计时；战斗 = 旗号/威胁/战力比 + 双方战力条 + 操作按钮 + 倒计时 + 坐镇预估，战报状态切高框展示全部摘要与缴获；地牢左侧牢墙虚线热区「⛏ 点墙挖隧道」（−5 秒/次 · 体力 −2 · 士气 −1 · 隔 0.8 秒），金框写刑期/自赎/好友捞 + 明细，底部仅「自赎」大按钮，下方虚线提示好友列表捞人 85 折。
- **按钮文字防溢出**：选项按钮 `.v5opts .ibtn` 可换行（`white-space:normal; overflow-wrap:anywhere`），不再像 V94 线上「塞钱通过 · 30 金」那样把字挤出框；大按钮文字单行省略兜底；金框内条目 `flex:0 0 auto`，内容超出时只在 `.fl` 内滚动，不再把标题/标签压扁。
- **港口页**：右侧 7 枚圆铜章竖排（市 / 航 / 兵 / 坞 / 酒 / 队 / 街，圆径 ≤49px、间距 4–6px，短屏自动收紧）；左侧只留 港口驻守 / 首航任务 / 每日委托（每日委托每行 = 任务 + 进度 + 奖励 + 领取按钮，单行不折行）；当前所在与 4 港目的地卡并入「航」铜章 = 选目的地页（大金框）；底部两个并排大按钮「船长舱明细 / 航海日志」。
- **范围**：纯客户端，无云端 SQL；`index.html` 490,054 B（crlf 7638 / loneLF 0）、gzip 约 164.6 KB；`audit.js` 323 项断言全部迁移到 V95 新结构（HUD 选底条、退出登录在明细标题、铜章坐标、`?v=95`、半透明例外底条等）。
- 校验：本地 audit **323/323**、`_v68` 14/14、`_v69` 16/16、longfuzz×3 零失败；`_sweep_v95.js` 在 320×568 / 360×640 / 375×667 / 390×844 / 430×932 五视口巡检 16 个状态：无横向滚动、无越界元素、无按钮文字溢出（仅 320/360 选目的地与 390 战报等长列表/长内容在框内滚动）。

## V96 变更（2026-12-20 · 文案去 tick 化 + 云端并队结算 P0 + 面板同源，本地完成未上线）

- **文案改成玩家看得懂**：战斗主按钮 `逐 tick 结算` → `⚔ 迎击`（海军巡逻）/ `⚔ 开战`（其他）；自动开打提示 `⏳ N 秒后自动迎击 / 开战（不选也会打）`；战报摘要与日志的 `N tick` 统一改成 `N 回合`（客户端 `resolveBattle / skirmish / fight`，云端 `bs_resolve_battle / bs_skirmish / bs_fight` 同步改）。
- **P0 云端 `bs_fight` 组队并战**（`docs/mp_v96_cloud.sql`，已在线执行；`bs_fight` prosrc 19,157 字符）：
  - 队长在 `bs_teams.status='sailing'` 且 ≥2 船时，新增 `bs_team_merge(p_leader,p_snap)` 读取各成员账号快照，按与客户端 `fleetShips/aggregateFleet/selfSide` 同一套规则合并：名册用 `tn|队长名|id` 前缀拼队、有效兵力 `总兵力 ×(1−0.08×(船数−1))`、船体系数/士气/机动按各船载兵数加权平均；敌人仍按队长单船快照与威胁档生成（`bs_gen_encounter` 未改），不再因组队把敌人拉强。
  - 战后：伤亡按各自船员 id 分别写回每个成员存档（`bs_sync_crew`，队长/英雄只重伤）；战利品按各船综合战力份额分账（`floor(总战利品 × 份额)`，余数归队长，合计一分不丢）；声望/通缉/缴获/入狱仍归队长；给每个队友写 `bs_events(kind='team_fight', payload={gold,loot,kind})`。
  - 单船/未组队时走原分支，逻辑与文案外行为不变；舰长本人拿 `loot_tot − 已分给队友`，`stats.loot / maxLoot` 记全队战利品；战败或敌方撤离不分账。
- **并队面板同源（P1 上半）**：战前战力条在多船时显示「我方 N 船 · 并队战力 X」，并补一行「⚑ 并队出战：N 船总兵力 ×0.92（每多 1 船 −8% 指挥衰减）；战胜战利品按各船综合战力份额分账，余数归旗舰」，与云端结算口径一致；`cloudHandleEvents` 新增 `team_fight` 分支（日志 + 弹窗「船队并战分账：+N 金（队长 X）」）。
- **未做（留待下轮）**：联机「事件战」仍由 `bs_vevent` 按队长单船结算，队友不参与事件战也不分事件战利品（P1 下半 `事件战分账` 需要改造 22.8 KB 的 `bs_vevent` 主流程，未改）；海军/通缉节奏与数值定标本轮只跑了矩阵与刑期表（见下），未动 CFG 数值。
- **定标矩阵（`_cal_v96.js`，160 seeds/格，8 人 × 二阶兵）**：R=0.70 胜率 1 船 67.5% → 5 船 83.1%；R=1.00 各船数 40.6%–51.9%；R=1.35 胜率 5%–31.9%（敌方人数取整造成非单调）。刑期：通缉 80 → 396 秒 / 赎金 792；120 → 564 秒 / 1128；150+ → 封顶 720 秒 / 1440。海军拦截（单船）：通缉 0 → 35%，80（×2）→ 95% 封顶，120（×3）→ 95%；3 船 80 → 78.8%。组队并战后海军敌人仍按单船锚定，2 船有效兵力 ≈1.84×、3 船 ≈2.76×，是「组队打不过海军」的直接修复。
- **校验**：云端用测试号（克隆模板号，事务内回滚）跑通 `bs_fight` 并队：2 船合并后 `eff = tot×0.92`、大胜战利品 544 金 → 队友 250 / 队长 294、队友名册 50→48（伤亡写回、`tn|` 前缀还原）、`team_fight` 事件 1 条、战报含「回合」且无 `tick`；测试数据已全部回滚（账号 / 队伍 / 事件 0 残留），`bs_v96_patch` 中转表已删除；单船分支未变。本地：audit **325/325**（新增 `V96-1`、`V96-2`）、`_v68` 14/14、`_v69` 16/16、longfuzz×3 零失败；390/320 视口并队战斗面板探针无越界/无溢出；`index.html` 490,683 B（crlf 7640 / loneLF 0）、gzip 约 161.0 KB。

## V97 变更（2026-12-20 · 事件战并队分账 + 并队文案，已上线）

- **P1 下半：事件战并队分账**（`docs/mp_v97_cloud.sql`，已在线热更；`bs_skirmish` prosrc 5,127 字符 / `bs_vevent` prosrc 27,105 字符）：
  - 云端 `bs_skirmish` 识别 `p_ev.__tm`（`bs_team_merge` 的合并结果）：船队 ≥2 船时用合并名册、`eff = 总兵力 ×(1−0.08×(n−1))`、加权船体系数/士气/机动交给 `bs_resolve_battle` 结算，战报里队友船员 id 带 `tn|成员名|` 前缀；单船与普通遭遇战路径不变。
  - 云端 `bs_vevent` 开场先 `bs_team_merge(队长名, 快照)`：7 处 `bs_skirmish` 调用改为并队结算（海盗小艇 / 商队 / NPC / 悬赏猎人 / 缉盗舰三档）；胜利后按 `bs_team_merge` 返回的各船 `power` 份额把本次事件战利品分给非旗舰船：读成员账号（`FOR UPDATE`）、从战报名册剥离 `tn|成员|` 前缀回写伤亡（`bs_sync_crew`）、`floor(战利品 × power/powtot)` 入账成员金币并存档（rev+1），同时写 `bs_events(kind='team_fight', payload={gold,loot,kind,src:'event'})`；队长拿 `战利品 − 已分队友`，结果文案追加「（并队 N 船分账：队友按战力份额共分 X 金，余 Y 金归你）」。战败/敌方撤离只回写伤亡不分账；声望/通缉/缴获/入狱仍归队长；单船行为与 V96 一致。
- **客户端**：本地 `vevent` 8 处战斗奖励统一走 `evLoot(g)`（`fleetShips()` + `splitGold(g,powerShares(ships,0))`，2 船起分、余数归旗舰，结果文案追加「（并队 N 船按战力分账，队友共分 X 金，旗舰实收 Y 金）」；5 处非战斗事件奖励不分账）；`cloudHandleEvents` 的 `team_fight` 按 `payload.src==='event'` 区分文案「船队事件战分账」/「船队并战分账」；`cloudTeamSettle` 拼 settle 补丁前先 `await cloudTeamPoll(true)` 刷新成员金币与名册，避免队长旧快照覆盖云端已入账的事件战份额（刷新后队伍已不在航行则直接退出）。
- **校验**：云端回滚测试（克隆模板号 + 2 船 `sailing` 队，结尾 `RAISE EXCEPTION` 回滚）跑通：海盗小艇大胜战利品 72 金 → 队友 33（`floor(72×62.7/134.8)`）/ 队长 39、`team_fight.src='event'` 1 条、成员名册无 `tn|` 前缀、结果含「并队 2 船分账」；测后账号 / 队伍 / 事件 0 残留、`bs_v97_patch` 已删。本地：`_v97_directed.js` 9/9（单船不分账 / 2 船与 3 船份额守恒 / 本地 `vevent` 两船实打 / 文案 / settle 先刷新）、audit **327/327**（`CW4` 改认 V97 写法，新增 `V97-1`、`V97-2`）、`_v68` 14/14、`_v69` 16/16、longfuzz×3 零失败；五视口巡检与 V96 同基线（17 项均为框内滚动）；390/320 视口事件战分账结果卡换行正常无溢出；`index.html` 491,884 B（crlf 7652 / loneLF 0）、gzip 约 161.0 KB。
- **未做**：海军/通缉节奏平衡与数值定标（P2/P3）只跑了模拟未改 `CFG`；E4 两拍事件未定；GitHub 未推。

## V98 变更（2026-12-20 · 名望绝对档 0–36 + 制裁舰镜像 + 战败罚则 + 押人赏金 / 通缉榜，**已上线**；含 A→B→D→C→E 修复轮 + 黑吃黑/送牢不限次·赏金封顶 500）

- **为什么**：V97 之前威胁档按「声望相对三档 + 敌战力锚定己方」随玩家一起膨胀，高阶没有绝对标尺；V98 改成 0–36 档绝对表——同档混编参考队 ×0.935 / 1.00 / 1.05，三档固定权重（弱 35% / 强 25%，平档吃余量），同档平档约五五开；名望 >36 档或悬赏 ≥570 交给镜像制裁舰压回来。
- **规则（已实现）**：
  - **敌兵混编 + 绝对档**：`V98_ARCH`（单桅 0–5 / 双桅 6–9 / 三桅 10–15 / 大船 16–36）+ `V98_DIST`（10 段兵阶分布；头目 `1+floor(t/3)`、头目阶 `1+floor(t/4)`、其余水手按分布抽阶并 4 兵种轮转，t≥3 全队 buff 0.12 封顶参考编制）；`v98Recipe(t)` → `v98Pref(t)`；`E(t)=P_ref(t)×V98_FLAT(1.06)×成长(2.108^((t−27)/9)，t≤27 为 1)×顶段(t>32 起每档 ×0.85，36 档 = 0.85)`。三档 `TIER_WEAK 0.935 / TIER_EVEN 1.00 / TIER_STRONG 1.05`，权重 `V98_BAND_W 35 / V98_BAND_S 25`；`foeTier` 按身份调权重（劫掠 w−6/s+6、商队 w+8/s−6、缉盗舰 w−10/s+5、海军 w−6/s+6），连败 ≥2 或 fit ≤3 时 mercy 不出强档。
  - **敌生成同源**：`makeEnemy` 非 legacy 走 `v98Foe(v98E(T)×mult, T)`（同参考编制，全队 buff 缩放到目标战力）；`npcFoe` / `navyCardFoe` 同口径；`encounter / skirmish / fight / vevent` 共用。28 档起单船参考跟不上（27 档后成长 1→2.24，33–36 再 ×0.85），留给 2–5 船队。
  - **制裁舰（镜像你队）**：`v98SanctionFoe(key)` 复制 `selfSide()` 当前出征编制（船、船员阶位、英雄头目原样，含并队 `__tm` 编制），全队 buff ×0.90 / 1.05 / 1.12（`V98_SANC_MULT_W/E/S`）；出现条件：名望超 36 档（声望 ≥1480）时事件遭遇有 `20% + 10%×超档层数`（封顶 60%）概率，悬赏 ≥570（`V98_BOUNTY_TOP`）缉盗舰直接换制裁版；战卡 / 缉盗舰卡标「制裁舰（镜像你队）」。
  - **战败罚则全路径**：名望 −10%（`V98_REP_LOSS`，至少 5，`v98RepLossDefeat` 写日志 `名望 −X（A→B · 现 T 档）`）；普通战败另被抢 15% 金（封顶 300）、被夺 25% 货、耐久 −15 漂流回港；被海军 / 猎人 / 缉盗舰押走（`__noGold`）只走坐牢 / 赎金不重复抢金；坐牢再折名望 10%（至少 5）。战报明细新增「战败被抢 N 金（15% · 封顶 300）」「名望 −R（before→after · 现 T 档）」「战败被夺货」。
  - **洗白 20%–25%**：`wantedClearRate()=0.20+rand×0.05`，`wantedClear(b)=min(b, clamp(round(b×rate),25,80))`（洗白不超过当前悬赏）；投降 / 被押 / 坐牢 / 被玩家押走统一走 `bs_v98_wanted_clear`（云端）与 `wantedClear`（本地）。
  - **押人领赏**：处置真人败者（`imprison` / `surrenderClear` / `v98JailReward`）时对方悬赏 ≥80 → 领 `40+悬赏×4`（封顶 500）金、名望 +5、本次不加通缉、对方悬赏洗白 20%–25%（封 25–80）；<80 维持原规则（通缉 +8、无赏金，对方悬赏仍洗白）；刑期 `30+败者悬赏×2`（封顶 240 秒）。酒馆通缉榜 `bounty ≥80 ORDER BY bounty DESC LIMIT 50`（`bs_world`），只列悬赏 ≥80 真人（带 在线 / 离线 / 牢里 位置）。
  - **黑吃黑 / 送大牢不限次（2026-12-20 追加）**：`bs_raid` 取消「同一目标每日一次」（此前靠它占掉当天名额，导致同一人一天只能被送一次大牢）；现在同一个人同日可反复黑吃黑、打赢即可再押去地牢/领赏。每次押走洗白 20%–25%（封 25–80），赏金门槛 ≥80：悬赏洗到 80 以下后仍可送牢但无赏金、按旧规自己通缉 +8；赏金封顶 500（`40+悬赏×4`，悬赏 ≥115 封顶）。客户端文案同步（联机海域去「每日一次」、通缉榜说明改为仅海上黑吃黑）。
- **客户端**：`CFG` 新增 `V98_*`、`FAME_TIER_REP 40 / FAME_TIER_MAX 36`；`threatOf` 改绝对档 + 悬赏线 `v98NavyPower(b)=6×1.3^(b/25−1)`；`foeTier / tierLabel / tierRel` 改绝对档标签（斥候小队 / 本队 / 倾巢主力、巡逻艇 / 巡逻舰 / 旗舰、巡缉艇 / 缉盗舰 / 提督旗舰）与「同档 T× 基准的 N% · 实际约 r× 你的战力」；战卡、缉盗舰卡、航线 NPC 卡、坐牢页、战报文案同步；`fight`（本地）与 `cloudFight` 写入 `r.pen`（被抢金 / 折名望 / 被夺货明细）。
- **云端**（`docs/mp_v98_cloud.sql`，107,918 B；**已于 2026-12-20 上线执行**：经暂存表 `bs_v98_stage` 按行分 19 块原文（逐块 md5 对齐、总 65,190 B / md5 `5a8e70c8…`）后单条 `DO` 原子 `EXECUTE`，`bs_raid` 去限次补丁同批生效）：新增 `bs_v98_recipe / bs_v98_foe / bs_v98_sanction_foe / bs_v98_wanted_clear / bs_v98_seize_cargo`；重写 `bs_foe_tier`、`bs_make_enemy`、`bs_gen_encounter`、`bs_navycard_foe`、`bs_skirmish`、`bs_dispo`、`bs_world`；`bs_fight`（3 处）、`bs_vevent`（13 处）按线上原文锚点替换（含各段 post-check）。校验（修复轮重跑）：`bs_v98_wanted_clear`(s11) + 补丁尾段 + 断言/行为测试合成 30,525 B 的 `DO` 块（原文 md5 `85b7336b…`；base64 40,700 字 md5 `c209d0b9…`），经暂存表 `bs_v98_stage` 分片（≤1200 字/块，逐块 md5 对齐）重组 → `EXECUTE` → 锚点命中 + post-check + `wanted_clear` 边界（0→0、10→10、30→25、200/500 封 40–50/80）+ `bs_v98_rep_loss` 已删 + `bs_dispo` 守卫 SQL（无 raid 拦截 / 败场 raid 拦截 / 胜场 raid 通过 / 重复处置拦截 / 置空行为）+ `lossStreak`、`pen`、`v_enc` json 表达式 → 末尾 `RAISE EXCEPTION 'V98FIX_COMPILE_AND_GUARD_OK'` 回滚；复查线上 `bs_fight` 仍含 `0.12 * v_T`、`bs_vevent` 仍含 `v_enc_gen ->`、`bs_dispo` 无 `v_raid_at`、无 `bs_v98_wanted_clear` / `bs_v98_rep_loss`，24 账号 / 3 队 / 327 事件未变，暂存表已删。追加轮（赏金封顶 500 + `bs_raid` 去限次）另做云库回滚行为验证：`bs_v98_jail_reward` 79→0 / 80→360 / 114→496 / 115 起封 500；新 `bs_dispo` 编译且 `LEAST(500, 40 + v_tb * 4)`；线上 `bs_raid` 去限后同目标同日 4 胜 1 负全部成功、送牢 3 次赏金 500 / 500 / 0（悬赏 20 时无赏金、自己通缉 +8）、同场重复处置被拦截 → `RAISE EXCEPTION 'V98FIX2_OK_ROLLBACK'` 回滚；复查线上 `bs_raid` 仍含每日守卫、`bs_dispo` 仍无 `LEAST(500)`、无 `zz98` 测试号，24 账号 / 3 队 / 327 事件未变。
  - **已含 bs_encounter**：本版 SQL 正文已包含新版 `bs_encounter`（`s20`：先 `bs_team_merge(a.name, v_snap)` → 把 `__tm` 传给 `bs_gen_encounter`）；正式上线只需整份执行 `docs/mp_v98_cloud.sql`，无需再补补丁。
- **修复轮（A→B→D→C→E，已随 V98 上线）**：
  - **同档五五开 / 档位上限 / 系数对齐**：`bs_v98_wanted_clear` = `LEAST(floor(b), GREATEST(25, LEAST(80, round(b×rate))))`（洗白不超过当前悬赏）；客户端 `wantedClear(b)` 同步 `min(b, clamp(round(b×rate),25,80))`；坐牢页旧档只在 `j.clear===undefined` 时生成、不再每次渲染重掷；`bs_fight` 敌档上限 6→36（`vft0/vft1`）、敌 buff 系数 0.12/0.15/0.10 → 0.025/0.03/0.017（`vfc0..vfc5`）；删除死代码 `bs_v98_rep_loss`（云端 + 客户端）、`skirmishSize`、`v98BountyOver`。
  - **连败与战败明细**：`bs_skirmish` / 客户端 `skirmish` 战败 `lossStreak+1`、胜清零；`bs_fight` 战败段写 `pen`（gold / rep / repBefore / repAfter / cargo）；`cloudFight` 仅在战报无 `pen` 时兜底计算。
  - **`bs_dispo` 防刷校验**：每场胜仗只能处置一次——须存在今日（Asia/Shanghai 日界）对同一目标的胜场 `bs_ledger kind='raid'`（`bs_raid` 胜场写 `{taken}`、败场写 `{won:false}`），且该场之后无 `dispo_release` / `dispo_jail` 事件，否则拒绝（不存在可重复处置）；同日可反复黑吃黑，每赢一场可押一次。
  - **黑吃黑 / 送牢不限次 + 封顶 500（追加）**：新增 `bs_raid` 锚点补丁段删去「同一目标每日一次」检查（post-check 断言 `今日已经劫过这位船长` / `date_trunc` 不再存在、胜/败 ledger 写入保留）；`bs_v98_jail_reward` / `bs_dispo` 的赏金 `LEAST(800 → 500, 40 + 悬赏×4)`；客户端 `V98_JAIL_REWARD_CAP 500`、联机海域文案去「每日一次」、通缉榜说明改为仅海上黑吃黑。
  - **`bs_vevent` 海军逃跑失败遭遇修复**：锚点 #8 改为整两行替换并直接 `jsonb_build_object` 构造 `v_enc`——原只替换 `bs_gen_encounter` 一行、残留的 `v_enc := v_enc_gen -> 'enc'` 会把新卡覆盖成 NULL 导致永远不生成遭遇；post-check 断言 `v_enc_gen ->` 不再存在。
  - **客户端同源**：`encounter(kind,rng,src,pinned,preset)` 支持 `preset={T,ti,enemy,sanction}`，`vevent` 海军逃跑失败传 `preset`；`navyCardCrew(ti)` 走 `v98Foe(v98E(T)×mult)`；`npcTier / npcFoe` 走 `threatOf('海军巡逻')`；事件卡标题按 `roster.length` 显示人数。
- **校验回归（本地）**：`audit.js` **331/331**（新增 V98FIX-1..4；押人赏金断言改 115 起封 500：`v98JailReward(80)=360 / 114=496 / 115+=500`；AM12 洗白改 350 悬赏档、D1 洗白 30–38 等断言更新）；`_v68` 14/14、`_v69` 16/16、longfuzz×3 `fails:[]`、`invCount:0`；`_v98_matrix100.js` / `_v98_playtest.js` / `_v98_t90.js`（rewards `[[0,0],[79,0],[80,360],[121,500],[190,500],[328,500]]`）/ `_v98_copy_shots.js` 修复轮与追加轮后重跑通过；五视口巡检与 HEAD 逐一 diff 完全一致（17 条均为市场 / 船坞 / 大厅 / 选船既有可滚动面板长列表，无新增溢出）。
- **范围**：`index.html` **512,793 B**（crlf 7888 / loneLF 0，gzip 173,241 B）；`audit.js`（233,397 B，gzip 74,293 B）、`docs/mp_v98_cloud.sql`（107,918 B）、`README.md`、项目记忆；`index.html.v98.bak` 留档（gitignored）。**已于 2026-12-20 上线**：部署 `verified: true`，shareLink 不变；线上 `/?sharecode=TY4X7JVTGX` 200、gzip 解压 512,793 B / md5 `21dbf1e933e9f8138718fcdbe21104c0` 与本地逐字节一致、`Cache-Control: no-store, no-cache, must-revalidate`；`audit.js` 233,397 B / `sdk` 60,265 B（max-age 86400）、`port_bg.webp` 194,064 B（7 天）均 200；`app.py`、未知路径 404，`docs/`、`.tmp_ref` 等 403，无 sharecode 403。线上真机冒烟 `_online_v98.js`（390×844，不写库）PASS：`CLOUD_MODE=true`、`CFG.V98_JAIL_REWARD_CAP=500`、`v98JailReward` 79→0 / 80→360 / 114→496 / 115→500 / 500→500、文案含「不限次数」「封顶 500」且无「同一目标每日一次」、`hx=0`、EXC 0 CERR 0；`crpc('bs_v98_jail_reward',{p_b:114})=496`（线上云函数已是 V98）、`bs_world` 伪 token 返回登录过期。未建测试号（24 账号 / 3 队 / 327 事件 / 320 ledger 与上线前一致）。

## 发布备忘

- 非运行文件先移出到 `../_deploy_stash_vNN`，只保留：`app.py`、`index.html`、`audit.js`、`sdk/`、12 张 `*_bg.webp`。
- 用站点部署工具发布后：`curl` 核对首页字节/md5/no-store 与 WebP 200；线上真机冒烟；按条件清理测试账号。
- **V98 上线（2026-12-20 23:4x 已完成）**：云库按 `docs/mp_v98_cloud.sql` 的 `DO $v98patch$` 块（已含新版 `bs_encounter` → `__tm` 与 `bs_raid` 去限次）经 `bs_v98_stage` 分块 → 单条 `DO` 原子 `EXECUTE`（线上复核：`bs_raid` 无每日守卫 / 无 `date_trunc` md5 `4f830675…`、`bs_dispo` 含 `LEAST(500, 40 + v_tb * 4)` 与 `v_raid_at` 守卫 md5 `47746b24…`、`bs_encounter` 含 `bs_team_merge`/`v_genin`、`bs_fight` 含 `0.025 * v_T` 与 `bs_v98_wanted_clear`、`bs_vevent` 含 `bs_v98_foe`、`bs_v98_*` 14 个、暂存表已删）；随后瘦身 157 项至 `../_deploy_stash_v98` → `workbuddy_sites_deploy` → curl 核对 → 线上冒烟 → 文件搬回、删 stash 与截图。
