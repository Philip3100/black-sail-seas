# 黑帆海域

海盗跑商 + 联机海域：纯静态单页（`index.html`）+ 轻量 Python 静态分发层（`app.py`）+ 云库函数（`docs/mp_v8x_cloud.sql`）。

- 线上试玩：https://black-sail-seas.app.workbuddy.host/?sharecode=TY4X7JVTGX
- 当前版本：**V90**

## 目录

| 路径 | 说明 |
| --- | --- |
| `index.html` | 游戏本体（单文件，内联 CSS/JS；必须保留 CRLF 换行） |
| `app.py` | 静态分发：首页 no-store、白名单分发、gzip、WebP 缓存 7 天 |
| `audit.js` | 本地巡检（仅非线上域加载，320 项断言） |
| `sdk/workbuddy-cloud-sdk.js` | 同源云 SDK（账号 / 云存档 / RPC） |
| `*_bg.webp` | 12 张场景背景（919×1976，q80，合计约 2.7 MB） |
| `docs/mp_v8x_cloud.sql` | 各版本云端函数变更（当前库为 V89 函数 + V90 纯客户端存档字段） |

`.tmp_ref/`、`assets/`、旧 `*_bg.jpg` 已在 `.gitignore` 中排除（本地测试脚本 / 浏览器 profile / 美术原型）。

## 本地运行

```bash
python app.py        # http://127.0.0.1:3000
```

## V90 变更（2026-12-20）

- **性能**：12 张场景背景 JPG → WebP（q80），8.09 MB → 2.70 MB（省 67%）；版本串统一 `?v=90`；`app.py` 显式登记 `image/webp`。
- **首航任务（新号）**：① 酒馆后厨打工 → ② 市场买 1 件货 → ③ 另一港卖出 1 件货；完成 +100 金 + 10 声望。旧档自动视为已完成。
- **每日委托**：每天按日期确定性抽 3 条（全服同题）：打工 / 买入 / 卖出 / 航行抵港 / 打赢战斗；进度当日累计、手动领奖、每日 0 点刷新；随快照云端存档。

## 发布备忘

- 非运行文件先移出到 `../_deploy_stash_vNN`，只保留：`app.py`、`index.html`、`audit.js`、`sdk/`、12 张 `*_bg.webp`。
- 用站点部署工具发布后：`curl` 核对首页字节/md5/no-store 与 WebP 200；线上真机冒烟；按条件清理测试账号。
