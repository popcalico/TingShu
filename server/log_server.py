#!/usr/bin/env python3
"""听评书 设备日志 + 推荐名录服务。

接口：
    POST   /report              设备上报日志
    GET    /list                有哪些设备回传过
    GET    /tail?device=&limit= 某台设备最近的日志
    GET    /export?device=      整台设备的全量日志（纯文本，喂给 AI 分析）
    POST   /rename              改设备显示名 {"device": "...", "name": "爷爷的手机"}
    DELETE /device?device=      删掉一台设备的全部日志
    GET    /catalog             读推荐名录（和静态 recommend.json 同一份）
    PUT    /catalog             写推荐名录 {"items": [...]}，同时刷新静态文件
    POST   /state               设备心跳：现在在听哪本书、第几回、第几秒
    GET    /state?device=       某台设备最近的状态（含最近 60 次历史）
    PUT    /remote              家属下发远程指令（恢复到某书某回某秒 / 暂停）
    GET    /remote?device=      设备轮询取指令（也带 applied 回执）
    POST   /remote/ack          设备回报"指令已执行/失败原因" 

存储：<DATA>/<deviceId>/<YYYY-MM-DD>.jsonl，一天一个文件。
每行是"日志条目 + 设备信息"，直接用 jq / pandas 就能分析。

为什么用标准库：这台服务器上只跑 nginx 和 frps，为一个小接口装
FastAPI/uvicorn 不值得；标准库的 ThreadingHTTPServer 撑几百台设备够用。

部署：
    cp log_server.py /opt/tingshu-log/
    TS_LOG_TOKEN=xxx TS_LOG_PORT=8790 python3 /opt/tingshu-log/log_server.py
nginx 反代： location /tingshu-log/ { proxy_pass http://127.0.0.1:8790/; }

安全：
- 所有接口都要 X-TS-Token，值由环境变量 TS_LOG_TOKEN 指定
- 只写自己的数据目录，不接受任何路径参数（设备名做了白名单过滤）
- 单次请求体上限 8MB，单条日志超长直接截断
"""
import json
import os
import re
import shutil
import time
from datetime import datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

TOKEN = os.environ.get('TS_LOG_TOKEN', '')
DATA = os.environ.get('TS_LOG_DIR', '/opt/tingshu-log/data')
PORT = int(os.environ.get('TS_LOG_PORT', '8790'))
KEEP_DAYS = int(os.environ.get('TS_LOG_KEEP_DAYS', '30'))
MAX_BODY = 8 * 1024 * 1024

# 名录写到这里；同时镜像一份到 nginx 的静态目录，
# 这样 App 既能从 /tingshu/recommend.json 拉，也能在这个服务上写。
CATALOG = os.environ.get('TS_CATALOG_PATH', '/opt/tingshu-log/catalog.json')
CATALOG_PUBLIC = os.environ.get('TS_CATALOG_PUBLIC', '/opt/tingshu/www/recommend.json')

# 远程配置：设备状态心跳 + 家属下发指令，一设备一文件
STATE_DIR = os.environ.get('TS_STATE_DIR', '/opt/tingshu-log/state')
REMOTE_DIR = os.environ.get('TS_REMOTE_DIR', '/opt/tingshu-log/remote')

SAFE = re.compile(r'[^A-Za-z0-9_.-]')

# ---------------------------------------------------------------------------
# 家庭（2026-12-13 起的**影子实验**）
#
# 目的：验证"只有同一个家庭的设备可以相互管理"这套判定，**不改变任何现有行为**。
#
#   TS_FAMILY_MODE=off     完全关闭（等于没有这段代码）
#   TS_FAMILY_MODE=dryrun  默认：所有接口照常放行，只记录"如果开启会拦谁"
#   TS_FAMILY_MODE=enforce 真正拦截（本阶段**不启用**）
#
# 被控类接口（上报/心跳/取指令/回执）**任何模式下都不拦**——
# 那是老人机活下去的四个接口，改造绝不能碰。
# ---------------------------------------------------------------------------
FAMILY_FILE = os.environ.get('TS_FAMILY_FILE', '/opt/tingshu-log/family.json')
DRYRUN_DIR = os.environ.get('TS_DRYRUN_DIR', '/opt/tingshu-log/dryrun')
FAMILY_MODE = (os.environ.get('TS_FAMILY_MODE', 'dryrun') or 'dryrun').strip().lower()

# 老人机用的四个接口 + 存活检查：永不拦
CONTROL_ROUTES = {
    ('POST', '/report'), ('POST', '/state'), ('GET', '/remote'),
    ('POST', '/remote/ack'), ('GET', '/health'),
}
# 家属管理用的接口：未来要求"家庭密钥 + 最低版本"
ADMIN_ROUTES = {
    ('GET', '/list'), ('GET', '/tail'), ('GET', '/export'), ('GET', '/state'),
    ('POST', '/rename'), ('DELETE', '/device'), ('PUT', '/catalog'), ('PUT', '/remote'),
    ('POST', '/family/addDevice'), ('GET', '/family/summary'),
}
MIN_ADMIN_CODE = int(os.environ.get('TS_MIN_ADMIN_CODE', '49'))

_family_cache = {'mtime': 0.0, 'members': {}}


def family_members():
    """读 family.json → {deviceId: role}。文件改了会自动重读（按 mtime）。"""
    try:
        mtime = os.path.getmtime(FAMILY_FILE)
    except OSError:
        return {}
    if mtime == _family_cache['mtime']:
        return _family_cache['members']
    doc = read_json_file(FAMILY_FILE, {})
    members = {}
    for it in (doc.get('devices') or []):
        if isinstance(it, dict):
            dev = safe_id(str(it.get('deviceId') or ''))
            if dev:
                members[dev] = str(it.get('role') or 'member')
    _family_cache['mtime'] = mtime
    _family_cache['members'] = members
    return members


def family_role(device_id):
    return family_members().get(safe_id(device_id or ''), '')


# 影子统计：被控按"设备+判定"计数，管理按条记录（量小）
_dry = {'since': int(time.time() * 1000), 'control': {}, 'admin': [], 'last_flush': 0.0}
_DRY_LOCK = __import__('threading').Lock()


def dryrun_note(kind, device, verdict, reason, route='', extra=None):
    """记录一次"如果开启会怎样"。**任何异常都吞掉**，绝不影响请求本身。"""
    if FAMILY_MODE == 'off':
        return
    try:
        with _DRY_LOCK:
            if kind == 'control':
                key = '%s|%s' % (safe_id(device or '?'), verdict)
                cell = _dry['control'].setdefault(key, {'n': 0, 'last': 0, 'reason': reason})
                cell['n'] += 1
                cell['last'] = int(time.time() * 1000)
                cell['reason'] = reason
            else:
                if len(_dry['admin']) < 300:
                    _dry['admin'].append({
                        'at': int(time.time() * 1000),
                        'route': route,
                        'device': safe_id(device or ''),
                        'verdict': verdict,
                        'reason': reason,
                        'extra': extra or None,
                    })
            now = time.time()
            if now - _dry['last_flush'] > 30:
                _dry['last_flush'] = now
                _flush_dryrun_locked()
    except Exception as e:  # 影子实验不能影响主流程
        print('dryrun error: %s' % e, flush=True)


def _flush_dryrun_locked():
    try:
        os.makedirs(DRYRUN_DIR, exist_ok=True)
        tmp = os.path.join(DRYRUN_DIR, 'summary.json.tmp')
        payload = {
            'mode': FAMILY_MODE,
            'minAdminCode': MIN_ADMIN_CODE,
            'since': _dry['since'],
            'updatedAt': int(time.time() * 1000),
            'control': _dry['control'],
            'admin': _dry['admin'][-200:],
        }
        with open(tmp, 'w', encoding='utf-8') as f:
            json.dump(payload, f, ensure_ascii=False)
        os.replace(tmp, os.path.join(DRYRUN_DIR, 'summary.json'))
    except Exception as e:
        print('dryrun flush error: %s' % e, flush=True)



def safe_id(name: str) -> str:
    """设备 ID 只允许字母数字和 -_.，防止目录穿越。"""
    return SAFE.sub('', str(name or ''))[:48] or 'unknown'


def label(v, n=60):
    s = str(v or '')
    return s[:n]


def day_path(device: str, ts_ms: int) -> str:
    day = datetime.fromtimestamp(ts_ms / 1000.0).strftime('%Y-%m-%d')
    d = os.path.join(DATA, device)
    os.makedirs(d, exist_ok=True)
    return os.path.join(d, day + '.jsonl')


def write_meta(device: str, meta: dict):
    d = os.path.join(DATA, device)
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, 'device.json'), 'w', encoding='utf-8') as f:
        json.dump(meta, f, ensure_ascii=False)


def read_json_file(path: str, default):
    try:
        with open(path, encoding='utf-8') as f:
            return json.load(f)
    except Exception:
        return default


def write_json_file(path: str, obj):
    os.makedirs(os.path.dirname(path) or '.', exist_ok=True)
    tmp = path + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(obj, f, ensure_ascii=False)
    os.replace(tmp, path)


def collapse_history(hist) -> list:
    """把"同一本书同一回"的连续心跳压成一条（保留最新）。

    老数据里每一回都留着两条（准备一条、出声一条），1.1.41 之前的心跳还会
    每 30 秒追加一条。这里在**读取时**统一折叠：不管历史里存的是什么，
    家属看到的时间线每回只有一行。
    """
    if not isinstance(hist, list):
        return []
    out = []
    for row in hist:
        if not isinstance(row, dict):
            continue
        st = row.get('state') if isinstance(row.get('state'), dict) else {}
        key = (st.get('bookId'), st.get('source'), st.get('chapterIndex'))
        if out:
            prev = out[-1].get('state') or {}
            if (prev.get('bookId'), prev.get('source'), prev.get('chapterIndex')) == key:
                out[-1] = row          # 合并：只留最新那条（位置/时间都更新）
                continue
        out.append(row)
    return out


def read_meta(device: str) -> dict:
    p = os.path.join(DATA, device, 'device.json')
    try:
        with open(p, encoding='utf-8') as f:
            return json.load(f)
    except Exception:
        return {}


def merge_device(old: str, new: str) -> int:
    """把旧设备号的日志并到新设备号下，然后删掉旧目录。

    用途：设备 ID 从"随机串"改成"基于 ANDROID_ID 的稳定串"之后，
    同一台手机升级后 ID 会变——不合并的话，日志页上就多出一台"陌生设备"。
    合并是幂等的：旧目录不在了就直接返回。
    """
    if not old or not new or old == new:
        return 0
    src = os.path.join(DATA, old)
    dst = os.path.join(DATA, new)
    if not os.path.isdir(src):
        return 0
    os.makedirs(dst, exist_ok=True)
    moved = 0
    for name in os.listdir(src):
        if not name.endswith('.jsonl'):
            continue
        try:
            with open(os.path.join(src, name), 'rb') as rf, \
                    open(os.path.join(dst, name), 'ab') as wf:
                shutil.copyfileobj(rf, wf)
            moved += 1
        except Exception as ex:
            print('merge fail %s: %s' % (name, ex), flush=True)
    shutil.rmtree(src, ignore_errors=True)
    return moved


def read_catalog() -> dict:
    """优先读可写的那份，读不到再读静态镜像。"""
    for p in (CATALOG, CATALOG_PUBLIC):
        try:
            with open(p, encoding='utf-8') as f:
                doc = json.load(f)
            if isinstance(doc, dict):
                return doc
            if isinstance(doc, list):
                return {'version': 1, 'items': doc}
        except Exception:
            continue
    return {'version': 1, 'items': []}


def write_catalog(items) -> dict:
    """写名录：可写文件 + 静态镜像各一份，App 拉哪个都一致。"""
    doc = {
        'version': 1,
        'updatedAt': datetime.now().strftime('%Y-%m-%d %H:%M'),
        'items': items,
    }
    for p in (CATALOG, CATALOG_PUBLIC):
        try:
            d = os.path.dirname(p)
            if d:
                os.makedirs(d, exist_ok=True)
            tmp = p + '.tmp'
            with open(tmp, 'w', encoding='utf-8') as f:
                json.dump(doc, f, ensure_ascii=False, indent=2)
            os.replace(tmp, p)
        except Exception as ex:
            print('catalog write fail %s: %s' % (p, ex), flush=True)
    return doc


def iter_entries(device: str):
    """按时间顺序遍历某台设备的全部日志。"""
    d = os.path.join(DATA, device)
    if not os.path.isdir(d):
        return
    files = sorted(f for f in os.listdir(d) if f.endswith('.jsonl'))
    for name in files:
        try:
            with open(os.path.join(d, name), encoding='utf-8') as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        yield json.loads(line)
                    except Exception:
                        continue
        except Exception:
            continue


def prune_old():
    """删掉超过 KEEP_DAYS 的文件，避免无限增长。"""
    cutoff = datetime.now() - timedelta(days=KEEP_DAYS)
    try:
        for device in os.listdir(DATA):
            d = os.path.join(DATA, device)
            if not os.path.isdir(d):
                continue
            for name in os.listdir(d):
                if not name.endswith('.jsonl'):
                    continue
                try:
                    day = datetime.strptime(name[:10], '%Y-%m-%d')
                except Exception:
                    continue
                if day < cutoff:
                    try:
                        os.remove(os.path.join(d, name))
                    except Exception:
                        pass
    except Exception:
        pass


class Handler(BaseHTTPRequestHandler):
    server_version = 'tingshu-log/1.0'

    def log_message(self, fmt, *args):
        # 只记一行，别刷屏
        print('%s %s' % (self.address_string(), fmt % args), flush=True)

    # ---------- 基础 ----------

    def _json(self, code: int, obj):
        body = json.dumps(obj, ensure_ascii=False).encode('utf-8')
        self.send_response(code)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _text(self, code: int, text: str):
        body = text.encode('utf-8')
        self.send_response(code)
        self.send_header('Content-Type', 'text/plain; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _authed(self) -> bool:
        if not TOKEN:
            return False
        return self.headers.get('X-TS-Token', '') == TOKEN


    # ---------- 家庭影子判定（只记录，不拦截） ----------

    def _family_gate(self, method, path):
        """
        影子模式：算出"如果开启家庭校验，这次请求会不会被拦"，只记账。
        **返回值本阶段一律忽略**——enforce 阶段才会真正用。
        任何异常都不能影响原请求。
        """
        try:
            if FAMILY_MODE == 'off':
                return
            route = (method, path)
            if route in CONTROL_ROUTES:
                return          # 被控路径由各处理器自己按设备号记账
            if route not in ADMIN_ROUTES:
                return
            device = self._device_arg() or ''
            members = family_members()
            fam_key = self.headers.get('X-TS-Family-Key', '') or ''
            ver = self.headers.get('X-TS-Version', '') or ''
            if not fam_key:
                dryrun_note('admin', device, 'would_deny', 'no_family_key', route='%s %s' % route)
            elif device and device not in members:
                dryrun_note('admin', device, 'would_deny', 'device_not_in_family',
                            route='%s %s' % route)
            elif ver and ver.isdigit() and int(ver) < MIN_ADMIN_CODE:
                dryrun_note('admin', device, 'would_deny', 'version_too_old',
                            route='%s %s' % route, extra={'version': ver})
            else:
                dryrun_note('admin', device, 'would_allow', 'ok', route='%s %s' % route)
        except Exception as e:
            print('family gate error: %s' % e, flush=True)

    def _device_arg(self):
        qs = parse_qs(urlparse(self.path).query)
        return safe_id((qs.get('device') or [''])[0])

    # ---------- 接口 ----------

    def _read_json(self):
        try:
            n = int(self.headers.get('Content-Length') or 0)
        except ValueError:
            n = 0
        if n <= 0 or n > MAX_BODY:
            return None
        try:
            return json.loads(self.rfile.read(n).decode('utf-8'))
        except Exception:
            return None

    def do_POST(self):
        path = urlparse(self.path).path
        if not self._authed():
            return self._json(401, {'ok': False, 'error': 'unauthorized'})
        self._family_gate('POST', path)

        if path == '/family/addDevice':
            return self._family_add_device()

        if path == '/rename':
            payload = self._read_json()
            if not isinstance(payload, dict):
                return self._json(400, {'ok': False, 'error': 'bad json'})
            device = safe_id(payload.get('device'))
            name = label(payload.get('name'), 40)
            if not device:
                return self._json(400, {'ok': False, 'error': 'bad device'})
            meta = read_meta(device)
            meta['deviceId'] = device
            meta['deviceName'] = name
            meta['renamedAt'] = int(time.time() * 1000)
            write_meta(device, meta)
            return self._json(200, {'ok': True, 'device': device, 'name': name})

        # ---- 设备心跳：现在在听什么、听到哪儿 ----
        # 家属远程"恢复到误触之前"，靠的就是这一串历史。
        if path == '/state':
            payload = self._read_json()
            if not isinstance(payload, dict):
                return self._json(400, {'ok': False, 'error': 'bad json'})
            device = safe_id(payload.get('deviceId'))
            dryrun_note('control', device,
                        'would_allow' if family_role(device) else 'would_deny',
                        'in_family' if family_role(device) else 'not_in_family', route='POST /state')
            st = payload.get('state')
            if not device or not isinstance(st, dict):
                return self._json(400, {'ok': False, 'error': 'bad state'})
            clean = {}
            for k in ('bookId', 'source', 'title', 'chapterIndex',
                      'chapterTitle', 'positionMs', 'total', 'playing'):
                if k in st:
                    v = st.get(k)
                    clean[k] = v if isinstance(v, (int, float, bool)) else label(v, 80)
            now = int(time.time() * 1000)
            doc = read_json_file(os.path.join(STATE_DIR, device + '.json'), {})
            hist = doc.get('history')
            if not isinstance(hist, list):
                hist = []
            # 同一本书、同一回连续心跳（播放/暂停/30 秒一次）**合并成一条**：
            # 原来每一回都会留两条（开始一条、出声一条），家属看到的时间线
            # 每本书都是重复的，挑"恢复到哪儿"时很难选。
            last = hist[-1] if hist else None
            same = (isinstance(last, dict)
                    and isinstance(last.get('state'), dict)
                    and last['state'].get('bookId') == clean.get('bookId')
                    and last['state'].get('source') == clean.get('source')
                    and last['state'].get('chapterIndex') == clean.get('chapterIndex'))
            if same:
                last['at'] = now
                last['state'] = clean
            else:
                hist.append({'at': now, 'state': clean})
            hist = hist[-60:]          # 一小时内差不多够回溯
            write_json_file(os.path.join(STATE_DIR, device + '.json'),
                            {'updatedAt': now, 'state': clean, 'history': hist})
            return self._json(200, {'ok': True})

        # ---- 设备回报指令执行结果 ----
        if path == '/remote/ack':
            payload = self._read_json()
            if not isinstance(payload, dict):
                return self._json(400, {'ok': False, 'error': 'bad json'})
            device = safe_id(payload.get('deviceId'))
            if not device:
                return self._json(400, {'ok': False, 'error': 'bad device'})
            dryrun_note('control', device,
                        'would_allow' if family_role(device) else 'would_deny',
                        'in_family' if family_role(device) else 'not_in_family', route='POST /remote/ack')
            p2 = os.path.join(REMOTE_DIR, device + '.json')
            doc = read_json_file(p2, None)
            if not isinstance(doc, dict):
                return self._json(200, {'ok': True, 'ignored': True})
            try:
                cid = int(payload.get('id') or 0)
            except (TypeError, ValueError):
                cid = 0
            # 只认最新那条的回报，老指令晚到的 ack 不该盖掉新的
            if cid and cid == doc.get('id'):
                doc['applied'] = {
                    'at': int(time.time() * 1000),
                    'ok': payload.get('ok') is True,
                    'message': label(payload.get('message'), 120),
                }
                write_json_file(p2, doc)
            return self._json(200, {'ok': True})

        if path != '/report':
            return self._json(404, {'ok': False, 'error': 'not found'})

        payload = self._read_json()
        if not isinstance(payload, dict):
            return self._json(400, {'ok': False, 'error': 'bad json'})

        device = safe_id(payload.get('deviceId'))
        dryrun_note('control', device,
                    'would_allow' if family_role(device) else 'would_deny',
                    'in_family' if family_role(device) else 'not_in_family', route='POST /report')
        entries = payload.get('entries') or []
        if not isinstance(entries, list):
            return self._json(400, {'ok': False, 'error': 'bad entries'})

        # 老版本用随机设备号；升级后同一台手机换成稳定号。
        # App 会把这些旧号一起报上来，这里把旧号的日志并进新号，
        # 日志页上就不会出现"同一台手机两条记录"。
        legacy = payload.get('legacyIds') or []
        merged = 0
        if isinstance(legacy, list):
            for old in legacy[:10]:
                merged += merge_device(safe_id(old), device)

        meta = {
            'deviceId': device,
            'deviceName': label(payload.get('deviceName'), 40),
            'model': label(payload.get('model'), 40),
            'manufacturer': label(payload.get('manufacturer'), 40),
            'sdk': payload.get('sdk'),
            'versionName': label(payload.get('versionName'), 20),
            'versionCode': payload.get('versionCode'),
            'lastSeen': int(time.time() * 1000),
            'lastCount': len(entries),
        }

        # 设备体检信息（版本/存储/缓存清单）。老版本 App 不带这个字段，
        # 那就保留上一次的，别把已有信息冲掉。
        stats = payload.get('stats')
        if isinstance(stats, dict):
            books = stats.get('cacheBooks')
            clean_books = []
            if isinstance(books, list):
                for b in books[:30]:
                    if not isinstance(b, dict):
                        continue
                    clean_books.append({
                        'title': label(b.get('title'), 60),
                        'source': label(b.get('source'), 10),
                        'cached': b.get('cached') if isinstance(b.get('cached'), (int, float)) else 0,
                        'total': b.get('total') if isinstance(b.get('total'), (int, float)) else 0,
                        'bytes': b.get('bytes') if isinstance(b.get('bytes'), (int, float)) else 0,
                    })
            shelf = stats.get('shelf')
            clean_shelf = []
            if isinstance(shelf, list):
                for b in shelf[:60]:
                    if not isinstance(b, dict):
                        continue
                    bid = label(b.get('id'), 60)
                    if not bid:
                        continue
                    clean_shelf.append({
                        'id': bid,
                        'source': label(b.get('source'), 10),
                        'title': label(b.get('title'), 80),
                        'author': label(b.get('author'), 40),
                        'count': b.get('count') if isinstance(b.get('count'), (int, float)) else 0,
                    })
            meta['stats'] = {
                'versionName': label(stats.get('versionName'), 20),
                'versionCode': stats.get('versionCode') if isinstance(stats.get('versionCode'), (int, float)) else 0,
                'model': label(stats.get('model'), 40),
                'manufacturer': label(stats.get('manufacturer'), 40),
                'sdk': stats.get('sdk') if isinstance(stats.get('sdk'), (int, float)) else 0,
                'cacheBytes': stats.get('cacheBytes') if isinstance(stats.get('cacheBytes'), (int, float)) else 0,
                'cacheLimit': stats.get('cacheLimit') if isinstance(stats.get('cacheLimit'), (int, float)) else 0,
                'cacheCount': stats.get('cacheCount') if isinstance(stats.get('cacheCount'), (int, float)) else 0,
                'shelfCount': stats.get('shelfCount') if isinstance(stats.get('shelfCount'), (int, float)) else 0,
                'wifiOnly': stats.get('wifiOnly') is True,
                'net': label(stats.get('net'), 10),
                'cacheBooks': clean_books,
                'shelf': clean_shelf,
                'at': int(time.time() * 1000),
            }

        saved = 0
        for e in entries:
            if not isinstance(e, dict):
                continue
            try:
                ts = int(e.get('t') or 0)
            except (TypeError, ValueError):
                continue
            if ts <= 0:
                continue
            row = {k: e.get(k) for k in ('t', 'lv', 'k', 'm', 'd') if k in e}
            row['deviceId'] = device
            row['model'] = meta['model']
            row['versionName'] = meta['versionName']
            try:
                with open(day_path(device, ts), 'a', encoding='utf-8') as f:
                    f.write(json.dumps(row, ensure_ascii=False) + '\n')
                saved += 1
            except Exception as ex:
                print('write fail: %s' % ex, flush=True)

        try:
            # 服务器上改过的名字要保住：手机每次上报都会带自己的 deviceName
            #（没改过就是型号），不特殊处理的话，改完第一次上报就被冲回去了。
            old_meta = read_meta(device)
            if not meta.get('stats') and old_meta.get('stats'):
                meta['stats'] = old_meta['stats']
            if old_meta.get('renamedAt'):
                meta['deviceName'] = old_meta.get('deviceName') or meta['deviceName']
                meta['renamedAt'] = old_meta['renamedAt']
            write_meta(device, meta)
        except Exception:
            pass
        prune_old()
        return self._json(200, {'ok': True, 'saved': saved, 'merged': merged})

    def do_PUT(self):
        path = urlparse(self.path).path
        if not self._authed():
            return self._json(401, {'ok': False, 'error': 'unauthorized'})
        self._family_gate('PUT', path)
        # ---- 家属下发远程指令 ----
        # 设备每 10 秒轮询一次 /remote，拿到 id 比上次大的就执行。
        # 只支持两种动作：resume（回到某书某回某秒）/ pause（先停下）。
        if path == '/remote':
            payload = self._read_json()
            if not isinstance(payload, dict):
                return self._json(400, {'ok': False, 'error': 'bad json'})
            device = safe_id(payload.get('device'))
            if not device:
                return self._json(400, {'ok': False, 'error': 'bad device'})
            action = label(payload.get('action'), 12) or 'resume'
            if action not in ('resume', 'pause'):
                return self._json(400, {'ok': False, 'error': 'bad action'})
            book = payload.get('book')
            if not isinstance(book, dict):
                book = {}
            try:
                idx = int(payload.get('chapterIndex') or 0)
            except (TypeError, ValueError):
                idx = 0
            try:
                pos = int(payload.get('positionMs') or 0)
            except (TypeError, ValueError):
                pos = 0
            now = int(time.time() * 1000)
            # book 允许带 chapters：家属"推送一本对方没有的书"时必须靠它，
            # 只给 id 的话对方手机没法加载（也不该让它偷偷去网上搜）。
            chapters = book.get('chapters')
            clean_chapters = []
            if isinstance(chapters, list):
                for i, c in enumerate(chapters[:2000]):
                    if not isinstance(c, dict):
                        continue
                    key = label(c.get('key'), 120)
                    if not key:
                        continue
                    clean_chapters.append({
                        'index': i,
                        'key': key,
                        'title': label(c.get('title'), 120),
                        'durationSec': c.get('durationSec') if isinstance(c.get('durationSec'), (int, float)) else 0,
                        'sizeBytes': c.get('sizeBytes') if isinstance(c.get('sizeBytes'), (int, float)) else 0,
                    })
            cmd = {
                'id': now,
                'action': action,
                'book': {
                    'id': label(book.get('id'), 60),
                    'source': label(book.get('source'), 10),
                    'title': label(book.get('title'), 80),
                    'author': label(book.get('author'), 40),
                    'chapters': clean_chapters,
                },
                'chapterIndex': max(0, min(idx, 5000)),
                'positionMs': max(0, min(pos, 24 * 3600 * 1000)),
                'note': label(payload.get('note'), 60),
                'createdAt': now,
                'applied': None,
            }
            write_json_file(os.path.join(REMOTE_DIR, device + '.json'), cmd)
            print('remote command -> %s: %s' % (device, cmd['action']), flush=True)
            return self._json(200, {'ok': True, 'command': cmd})

        if path != '/catalog':
            return self._json(404, {'ok': False, 'error': 'not found'})

        payload = self._read_json()
        if not isinstance(payload, dict):
            return self._json(400, {'ok': False, 'error': 'bad json'})
        items = payload.get('items')
        if not isinstance(items, list):
            return self._json(400, {'ok': False, 'error': 'items must be a list'})

        # 只留认识的字段，顺便挡住"整份 HTML 被写进去"这类事故
        clean = []
        for it in items[:300]:
            if not isinstance(it, dict):
                continue
            title = label(it.get('title'), 60).strip()
            if not title:
                continue
            clean.append({
                'title': title,
                'author': label(it.get('author'), 30).strip(),
                'keyword': label(it.get('keyword'), 80).strip(),
                'note': label(it.get('note'), 60).strip(),
            })
        if not clean:
            return self._json(400, {'ok': False, 'error': '名录不能为空'})

        doc = write_catalog(clean)
        print('catalog updated: %d items' % len(clean), flush=True)
        return self._json(200, {'ok': True, 'count': len(clean), 'updatedAt': doc['updatedAt']})

    def do_DELETE(self):
        path = urlparse(self.path).path
        if not self._authed():
            return self._json(401, {'ok': False, 'error': 'unauthorized'})
        self._family_gate('DELETE', path)
        if path != '/device':
            return self._json(404, {'ok': False, 'error': 'not found'})
        device = self._device_arg()
        if not device:
            return self._json(400, {'ok': False, 'error': 'bad device'})
        d = os.path.join(DATA, device)
        if not os.path.isdir(d):
            return self._json(200, {'ok': True, 'removed': False})
        shutil.rmtree(d, ignore_errors=True)
        print('device removed: %s' % device, flush=True)
        return self._json(200, {'ok': True, 'removed': True})

    def do_GET(self):
        path = urlparse(self.path).path
        if not self._authed():
            return self._json(401, {'ok': False, 'error': 'unauthorized'})
        self._family_gate('GET', path)

        if path == '/family/summary':
            return self._family_summary()
        if path == '/list':
            return self._list()
        if path == '/catalog':
            return self._catalog_get()
        if path == '/state':
            device = self._device_arg()
            if not device:
                return self._json(400, {'ok': False, 'error': 'bad device'})
            doc = read_json_file(os.path.join(STATE_DIR, device + '.json'), {})
            return self._json(200, {'ok': True, 'device': device,
                                    'state': doc.get('state'),
                                    'updatedAt': doc.get('updatedAt') or 0,
                                    'history': collapse_history(doc.get('history'))})
        if path == '/remote':
            device = self._device_arg()
            if not device:
                return self._json(400, {'ok': False, 'error': 'bad device'})
            dryrun_note('control', device,
                        'would_allow' if family_role(device) else 'would_deny',
                        'in_family' if family_role(device) else 'not_in_family', route='GET /remote')
            doc = read_json_file(os.path.join(REMOTE_DIR, device + '.json'), None)
            return self._json(200, {'ok': True, 'device': device,
                                    'command': doc if isinstance(doc, dict) else None})
        if path == '/tail':
            return self._tail()
        if path == '/export':
            return self._export()
        if path == '/health':
            return self._json(200, {'ok': True, 'devices': len(os.listdir(DATA)) if os.path.isdir(DATA) else 0})
        return self._json(404, {'ok': False, 'error': 'not found'})

    # ---------- 家庭（影子实验用的最小接口） ----------

    def _family_summary(self):
        members = family_members()
        doc = read_json_file(FAMILY_FILE, {})
        named = {}
        for it in (doc.get('devices') or []):
            if isinstance(it, dict):
                named[safe_id(str(it.get('deviceId') or ''))] = label(it.get('name'), 40)

        unclaimed = []
        if os.path.isdir(DATA):
            for dev in sorted(os.listdir(DATA)):
                d = os.path.join(DATA, dev)
                if not os.path.isdir(d) or dev in members:
                    continue
                meta = read_meta(dev)
                unclaimed.append({
                    'deviceId': dev,
                    'model': label(meta.get('model'), 40),
                    'versionName': label(meta.get('versionName'), 20),
                    'lastSeen': meta.get('lastSeen') or 0,
                })

        with _DRY_LOCK:
            _flush_dryrun_locked()
        dry = read_json_file(os.path.join(DRYRUN_DIR, 'summary.json'), {})

        return self._json(200, {
            'ok': True,
            'mode': FAMILY_MODE,
            'minAdminCode': MIN_ADMIN_CODE,
            'familyFile': {'path': FAMILY_FILE, 'exists': os.path.isfile(FAMILY_FILE)},
            'members': [{'deviceId': k, 'role': v, 'name': named.get(k, '')}
                        for k, v in sorted(members.items())],
            'unclaimed': unclaimed,
            'dryrun': {
                'control': _dry['control'],
                'admin': _dry['admin'][-50:],
            },
        })

    def _family_add_device(self):
        payload = self._read_json()
        if not isinstance(payload, dict):
            return self._json(400, {'ok': False, 'error': 'bad json'})
        device = safe_id(payload.get('device'))
        role = label(payload.get('role'), 10) or 'member'
        name = label(payload.get('name'), 40)
        if not device:
            return self._json(400, {'ok': False, 'error': 'bad device'})
        if role not in ('owner', 'admin', 'member'):
            role = 'member'
        doc = read_json_file(FAMILY_FILE, {})
        doc.setdefault('familyId', 'f_default')
        doc.setdefault('name', '家')
        doc.setdefault('createdAt', int(time.time() * 1000))
        arr = doc.setdefault('devices', [])
        for it in arr:
            if isinstance(it, dict) and safe_id(str(it.get('deviceId') or '')) == device:
                it['role'] = role
                if name:
                    it['name'] = name
                break
        else:
            arr.append({'deviceId': device, 'role': role, 'name': name,
                        'addedAt': int(time.time() * 1000)})
        try:
            os.makedirs(os.path.dirname(FAMILY_FILE), exist_ok=True)
            tmp = FAMILY_FILE + '.tmp'
            with open(tmp, 'w', encoding='utf-8') as f:
                json.dump(doc, f, ensure_ascii=False, indent=2)
            os.replace(tmp, FAMILY_FILE)
        except Exception as e:
            return self._json(500, {'ok': False, 'error': 'write failed: %s' % e})
        return self._json(200, {'ok': True, 'device': device, 'role': role})

    def _list(self):
        devices = []
        if os.path.isdir(DATA):
            for device in sorted(os.listdir(DATA)):
                d = os.path.join(DATA, device)
                if not os.path.isdir(d):
                    continue
                meta = read_meta(device)
                count = 0
                last = 0
                # 一遍扫完：条数 + 最后一条的时间。
                # 原来 lastAt 是"第一条"的时间（循环里 break 在开头），
                # 列表里显示的"最后上报"其实是这台设备最早的一条，看着就乱。
                for name in os.listdir(d):
                    if not name.endswith('.jsonl'):
                        continue
                    try:
                        with open(os.path.join(d, name), encoding='utf-8') as f:
                            for line in f:
                                if not line.strip():
                                    continue
                                count += 1
                                try:
                                    t = int(json.loads(line).get('t') or 0)
                                except Exception:
                                    continue
                                if t > last:
                                    last = t
                    except Exception:
                        pass
                devices.append({
                    'deviceId': device,
                    'deviceName': meta.get('deviceName') or '',
                    'model': meta.get('model') or '',
                    'manufacturer': meta.get('manufacturer') or '',
                    'versionName': meta.get('versionName') or '',
                    'versionCode': meta.get('versionCode'),
                    'stats': meta.get('stats'),
                    'lastSeen': meta.get('lastSeen') or 0,
                    'lastAt': last,
                    'count': count,
                })
        # 最近活跃的排前面：设备一多，谁是谁全靠这一列
        devices.sort(key=lambda x: max(x.get('lastSeen') or 0, x.get('lastAt') or 0), reverse=True)
        return self._json(200, {'ok': True, 'devices': devices})

    def _catalog_get(self):
        doc = read_catalog()
        items = doc.get('items') or []
        try:
            items = [x for x in items if isinstance(x, dict) and x.get('title')]
        except Exception:
            items = []
        return self._json(200, {
            'ok': True,
            'version': doc.get('version') or 1,
            'updatedAt': doc.get('updatedAt') or '',
            'count': len(items),
            'items': items,
        })

    def _tail(self):
        device = self._device_arg()
        qs = parse_qs(urlparse(self.path).query)
        try:
            limit = min(int((qs.get('limit') or ['300'])[0]), 2000)
        except ValueError:
            limit = 300

        rows = list(iter_entries(device))
        rows.sort(key=lambda r: int(r.get('t') or 0))
        rows = rows[-limit:]
        return self._json(200, {'ok': True, 'device': device, 'entries': rows})

    def _export(self):
        device = self._device_arg()
        meta = read_meta(device)
        rows = list(iter_entries(device))
        rows.sort(key=lambda r: int(r.get('t') or 0))
        lines = [
            '# 听评书 设备日志（服务器导出）',
            '设备：%s（%s %s）' % (meta.get('deviceName') or '未命名',
                                 meta.get('manufacturer') or '', meta.get('model') or ''),
            '设备ID：%s' % device,
            '版本：%s (%s)' % (meta.get('versionName') or '', meta.get('versionCode') or ''),
            '条数：%d' % len(rows),
            '----',
        ]
        for r in rows:
            ts = int(r.get('t') or 0)
            t = datetime.fromtimestamp(ts / 1000.0).strftime('%Y-%m-%d %H:%M:%S') if ts else '?'
            lv = {'i': '操作', 'w': '提醒', 'e': '错误'}.get(str(r.get('lv')), '?')
            msg = r.get('m') or ''
            data = r.get('d')
            extra = ''
            if isinstance(data, dict) and data:
                extra = '  ' + ' '.join('%s=%s' % (k, v) for k, v in data.items())
            lines.append('%s  %s  %s%s' % (t, lv, msg, extra))
        return self._text(200, '\n'.join(lines))


def main():
    if not TOKEN:
        raise SystemExit('请先设置 TS_LOG_TOKEN 环境变量')
    os.makedirs(DATA, exist_ok=True)
    srv = ThreadingHTTPServer(('127.0.0.1', PORT), Handler)
    print('listening on 127.0.0.1:%d, data=%s' % (PORT, DATA), flush=True)
    srv.serve_forever()


if __name__ == '__main__':
    main()
