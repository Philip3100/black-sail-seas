# -*- coding: utf-8 -*-
"""黑帆海域 · 静态分发层（参考 灵犀界 app.py 与 玄虚幻境 瘦身发布做法）

1. 首页 / index.html 强制 no-store：改一版立刻生效，微信 / QQ 内置浏览器不吐旧页。
2. 白名单分发：/、/index.html、12 张场景 WebP、同源云 SDK（sdk/workbuddy-cloud-sdk.js）
   与本地巡检脚本 audit.js（V83：runAudit 从首页剥离，联机域不加载）；其余路径（备份、
   测试脚本、assets 设计稿、.tmp_ref、目录列表）一律 404 —— 杜绝公开目录与备份泄漏。
3. 文本资源（html/js/json/css/svg）按 Accept-Encoding 响应 gzip，结果按 (mtime,size)
   缓存，index.html 约 501 KB → gzip 约 170 KB（V98 已上线 2026-12-20：名望绝对档 0–36 + 敌兵混编 + 制裁舰镜像 + 战败罚则 + 押人赏金封顶 500 / 通缉榜 + 黑吃黑/送大牢不限次，云端 SQL 见 docs/mp_v98_cloud.sql（已执行）；V97 事件战并队分账：云端 bs_vevent /
   bs_skirmish 并队结算分账，本地 vevent evLoot 分账 + team_fight 文案 + 到港 settle 先
   刷新船队；V96 文案去 tick 化（迎击/开战 + 回合）+ 云端 bs_fight 并队结算 P0 与并队
   战力面板同源；V95 美术排版改版：7 张新场景插画（航行/战斗/地牢/码头货栈/组队大厅/
   船坞/月光酒馆）+ 底部合并船长舱条 + 事件/战斗/地牢改用中间金框 + 选项按钮自动换行
   防溢出 + 港口 7 枚圆铜章竖排；V97 云端 SQL 见 docs/mp_v97_cloud.sql。
   此前 V94 事件体验：保留 E1 降密度 EVENT_MAX 8 /
   EVENT_BASE_SEC 14 / SPREAD 1，撤回 V93-E3 明码标价小字（事件选项保持盲选，代价由玩家
   自己玩出规律），纯客户端无 SQL；V92 合规补丁：
   在 V91「商业街店名/商品名过审（客户端 modNameCheck + 云端 bs_name_check / bs_shop /
   bs_street）」基础上——注册船长名同样过审：客户端 cloudGateSubmit / gateSubmit 仅在注册
   分支用 modNameCheck(name,'captain') 拦截（1–12 字，与店名/商品名同一词表；登录不拦，老号
   不会被锁），云端 bs_register 服务端复用 bs_name_check(v_name,12,1) 兜底，并拒绝纯数字/
   纯下划线船长名（防直连 RPC））。
4. 场景 WebP 强缓存 7 天（URL 自带 ?v= 版本串，换图时递增即可失效）；云 SDK 与 audit.js
   缓存 1 天；页面按需只加载当前场景一张图（本地首屏 2 个请求：html + port_bg.webp +
   本地巡检 audit.js；联机域首屏 html + SDK）。
5. 监听 PORT（默认 3000）与 0.0.0.0，静默访问日志。
"""
import gzip
import http.server
import io
import mimetypes
import os
import time

PORT = int(os.environ.get("PORT", 3000))

# 场景图已转 WebP（919×1976，q80，总体积 8.1MB→2.7MB）；Windows 注册表常缺 webp，显式登记 MIME
mimetypes.add_type("image/webp", ".webp")

# 运行期真正会被请求的文件（与 index.html 内引用逐一对应）
SCENE_IMAGES = {
    "port_bg.webp",
    "port_fish_bg.webp",
    "port_royal_bg.webp",
    "port_orient_bg.webp",
    "market_bg.webp",
    "voyage_bg.webp",
    "battle_bg.webp",
    "lobby_bg.webp",
    "dock_bg.webp",
    "tavern_bg.webp",
    "jail_bg.webp",
    "roster_bg.webp",
}

SDK_FILE = "sdk/workbuddy-cloud-sdk.js"
SDK_MAX_AGE = 86400  # 同源云 SDK：60KB，缓存 1 天，避免每次从 CDN 重拉
AUDIT_FILE = "audit.js"  # 本地/测试巡检脚本（联机域不加载），缓存 1 天

NO_STORE = "no-store, no-cache, must-revalidate"
IMAGE_MAX_AGE = 604800  # 7 天
GZIP_TYPES = {
    "text/html",
    "text/plain",
    "text/css",
    "text/javascript",
    "application/javascript",
    "application/json",
    "image/svg+xml",
}
GZIP_MIN_BYTES = 1024

_GZ_CACHE = {}
_GZ_CACHE_MAX = 8


def _gzip_variant(path):
    """返回 (原始体积, gzip 字节)；文件未变则复用上次压缩结果。失败返回 None。"""
    try:
        st = os.stat(path)
    except OSError:
        return None
    sig = (st.st_mtime_ns, st.st_size)
    hit = _GZ_CACHE.get(path)
    if hit is not None and hit[0] == sig:
        return hit[1], hit[2]
    try:
        with open(path, "rb") as fh:
            raw = fh.read()
    except OSError:
        return None
    body = gzip.compress(raw, 6)
    if len(_GZ_CACHE) >= _GZ_CACHE_MAX:
        _GZ_CACHE.clear()
    _GZ_CACHE[path] = (sig, len(raw), body)
    return len(raw), body


class Handler(http.server.SimpleHTTPRequestHandler):
    def _norm(self, path):
        """与 translate_path 同口径归一化（去查询串/片段）。"""
        p = path.split("?", 1)[0].split("#", 1)[0]
        return os.path.normpath(p).replace("\\", "/")

    def translate_path(self, path):
        path = path.split("?", 1)[0].split("#", 1)[0]
        norm = os.path.normpath(path).replace("\\", "/")
        if norm in ("/", ""):
            return os.path.join(os.getcwd(), "index.html")
        if norm == "/index.html":
            return os.path.join(os.getcwd(), "index.html")
        if norm.startswith("/") and norm[1:] in SCENE_IMAGES:
            return os.path.join(os.getcwd(), norm[1:])
        if norm == "/" + SDK_FILE:
            return os.path.join(os.getcwd(), SDK_FILE)
        if norm == "/" + AUDIT_FILE:
            return os.path.join(os.getcwd(), AUDIT_FILE)
        # 不在白名单：交回必然不存在的路径 → 基类自然回 404
        return os.path.join(os.getcwd(), "__denied__")

    def _cache_value(self):
        norm = self._norm(self.path)
        if norm in ("/", "/index.html"):
            return NO_STORE, 0
        if norm == "/" + SDK_FILE:
            return "public, max-age=%d" % SDK_MAX_AGE, SDK_MAX_AGE
        if norm == "/" + AUDIT_FILE:
            return "public, max-age=%d" % SDK_MAX_AGE, SDK_MAX_AGE
        base = os.path.basename(norm)
        if base in SCENE_IMAGES:
            return "public, max-age=%d" % IMAGE_MAX_AGE, IMAGE_MAX_AGE
        return NO_STORE, 0

    def send_head(self):
        path = self.translate_path(self.path)
        if os.path.isfile(path):
            ctype = self.guess_type(path)
            accept = self.headers.get("Accept-Encoding") or ""
            if ctype in GZIP_TYPES and "gzip" in accept.lower():
                gz = _gzip_variant(path)
                if gz is not None and gz[0] >= GZIP_MIN_BYTES and len(gz[1]) < gz[0]:
                    body = gz[1]
                    self.send_response(200)
                    self.send_header("Content-Type", ctype)
                    self.send_header("Content-Encoding", "gzip")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    return io.BytesIO(body)
        return super().send_head()

    def end_headers(self):
        cache_value, age = self._cache_value()
        self.send_header("Cache-Control", cache_value)
        if age == 0:
            self.send_header("Pragma", "no-cache")
            self.send_header("Expires", "0")
        else:
            # 给不认 Cache-Control 的老中间层兜底
            self.send_header("Expires", self.date_time_string(time.time() + age))
        self.send_header("Vary", "Accept-Encoding")
        self.send_header("X-Content-Type-Options", "nosniff")
        super().end_headers()

    def log_message(self, fmt, *args):
        pass  # 静默访问日志


if __name__ == "__main__":
    server = http.server.ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    server.serve_forever()
