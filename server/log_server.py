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
import threading
import time
from datetime import datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

TOKEN = os.environ.get('TS_LOG_TOKEN', '')
DATA = os.environ.get('TS_LOG_DIR', '/opt/tingshu-log/data')
PORT = int(os.environ.get('TS_LOG_PORT', '8790'))
KEEP_DAYS = int(os.environ.get('TS_LOG_KEEP_DAYS', '30'))

# 存储保护（1.2.3）：服务器只有 40G，日志虽小，但要防"某台设备刷屏"或磁盘被别人占满
MAX_DATA_MB = int(os.environ.get('TS_MAX_DATA_MB', '100'))       # data 目录总上限
MAX_DEVICE_DAY_MB = int(os.environ.get('TS_MAX_DEVICE_DAY_MB', '5'))  # 单设备单日文件上限
DISK_MIN_MB = int(os.environ.get('TS_DISK_MIN_MB', '300'))       # 磁盘剩余低于这个值就停止写入
_disk_warn_at = [0.0]
MAX_BODY = 8 * 1024 * 1024

# 名录写到这里；同时镜像一份到 nginx 的静态目录，
# 这样 App 既能从 /tingshu/recommend.json 拉，也能在这个服务上写。
CATALOG = os.environ.get('TS_CATALOG_PATH', '/opt/tingshu-log/catalog.json')
CATALOG_PUBLIC = os.environ.get('TS_CATALOG_PUBLIC', '/opt/tingshu/www/recommend.json')

# 远程配置：设备状态心跳 + 家属下发指令，一设备一文件
STATE_DIR = os.environ.get('TS_STATE_DIR', '/opt/tingshu-log/state')
REMOTE_DIR = os.environ.get('TS_REMOTE_DIR', '/opt/tingshu-log/remote')

# 设备号只允许字母数字和 -_。**不能允许点**：
# 原来允许 '.'，于是 `DELETE /device?device=..` 会 rmtree(DATA/..) ——
# 把 /opt/tingshu-log 整个删掉；`/report` 也会把 jsonl 写到数据目录外面。
SAFE = re.compile(r'[^A-Za-z0-9_-]')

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
FAMILY_DIR = os.environ.get('TS_FAMILY_DIR', '/opt/tingshu-log/families')
SUPREME_FILE = os.environ.get('TS_SUPREME_FILE', '/opt/tingshu-log/supreme.json')
FAMILY_CODE_LEN = 8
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
    ('POST', '/family/removeDevice'),
}
MIN_ADMIN_CODE = int(os.environ.get('TS_MIN_ADMIN_CODE', '49'))

_family_cache = {'mtime': 0.0, 'members': {}}

# 超管访问来源：IP 变了就记一条到 supreme-access.log。
# 超管身份只靠"服务器上的设备号"一个因子（用户决定），万一设备号泄露，
# 这里至少能看出"不是我常用的网络在操作"。
_sup_last_ip = {}


def note_super_access(device, ip):
    try:
        if _sup_last_ip.get(device) == ip:
            return
        _sup_last_ip[device] = ip
        line = '%s\t%s\t%s\n' % (
            datetime.now().strftime('%Y-%m-%d %H:%M:%S'), device, ip)
        with open(SUPREME_FILE + '.access.log', 'a', encoding='utf-8') as f:
            f.write(line)
        print('super access from %s (%s)' % (ip, device), flush=True)
    except Exception:
        pass
_members_cache = {'at': 0.0, 'data': None}

# 家庭码输错锁定（1.2.3）：同一来源 10 次错码 → 锁 60 秒
JOIN_MAX_FAILS = int(os.environ.get('TS_JOIN_MAX_FAILS', '10'))
JOIN_LOCK_SEC = int(os.environ.get('TS_JOIN_LOCK_SEC', '60'))
_join_fail = {}          # ip → {'n': 次数, 'until': 解锁时间戳}
_JOIN_LOCK = __import__('threading').Lock()


# ---------------------------------------------------------------------------
# 家庭 v2（2026-12-13 大改）
#
#   families/<familyId>.json  —— 一个家庭一个文件
#     { familyId, name, code(明文，8 位), keyHash, keySalt, createdAt,
#       devices: [{deviceId, role(owner|admin|member), name, addedAt}] }
#
#   supreme.json —— 超级管理员设备白名单
#     { "devices": ["<我的设备号>"], "note": "..." }
#     超管：跨家庭全权（看所有日志、对任意设备下发指令），**不需要加入家庭**。
#     设备号只存在服务器上，不进安装包、不进任何接口返回。
#
# 家庭码长期有效；不做"重置"，所以明文保存（文件权限 600），owner 在 App 里可随时再看。
# ---------------------------------------------------------------------------
# 2026-12-13 用户要求：家庭码只留**数字 + 字母，且不区分大小写**。
# 统一用大写存储与比对，去掉容易看错的 0/O、1/I/L，老年人念、家属输都省事。
CODE_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'
CODE_IGNORE_CASE = True


def gen_family_code(n=FAMILY_CODE_LEN):
    """8 位家庭码：大写字母 + 数字，不含易混淆字符，**不区分大小写**。

    保证至少各含一个数字和一个字母（否则 8 位全数字读起来像电话号码）。
    """
    import secrets as _secrets
    digits = '23456789'
    letters = 'ABCDEFGHJKMNPQRSTUVWXYZ'
    if n < 2:
        return ''.join(_secrets.choice(CODE_ALPHABET) for _ in range(n))
    chars = [_secrets.choice(digits), _secrets.choice(letters)]
    chars += [_secrets.choice(CODE_ALPHABET) for _ in range(n - 2)]
    _secrets.SystemRandom().shuffle(chars)
    return ''.join(chars)


def norm_code(v):
    """家庭码归一化：去空格/横杠，**统一大写**（不区分大小写地比对）。"""
    s = str(v or '').strip().upper()
    return ''.join(ch for ch in s if ch.isalnum())


def gen_token(n=32):
    import secrets as _secrets
    return _secrets.token_urlsafe(n)[:n]


def hash_key(key, salt):
    import hashlib
    return hashlib.sha256((salt + key).encode('utf-8')).hexdigest()


def families():
    """读全部家庭文件 → {familyId: doc}。按目录内容实时读（改了立即生效）。"""
    out = {}
    try:
        names = os.listdir(FAMILY_DIR)
    except OSError:
        return out
    for name in names:
        if not name.endswith('.json'):
            continue
        doc = read_json_file(os.path.join(FAMILY_DIR, name), None)
        if isinstance(doc, dict) and doc.get('familyId'):
            out[str(doc['familyId'])] = doc
    return out


def family_by_code(code):
    want = norm_code(code)
    if not want:
        return None
    for fam in families().values():
        if norm_code(fam.get('code')) == want:
            return fam
    return None


def family_by_device(device_id):
    device_id = safe_id(device_id or '')
    if not device_id:
        return None, ''
    for fam in families().values():
        for it in (fam.get('devices') or []):
            if isinstance(it, dict) and safe_id(str(it.get('deviceId') or '')) == device_id:
                return fam, str(it.get('role') or 'member')
    return None, ''


def supreme_ids():
    doc = read_json_file(SUPREME_FILE, {})
    out = set()
    for d in (doc.get('devices') or []):
        v = safe_id(str(d or ''))
        if v:
            out.add(v)
    return out


def save_family(fam):
    try:
        os.makedirs(FAMILY_DIR, exist_ok=True)
        path = os.path.join(FAMILY_DIR, '%s.json' % safe_id(fam['familyId']))
        tmp = path + '.tmp'
        with open(tmp, 'w', encoding='utf-8') as f:
            json.dump(fam, f, ensure_ascii=False, indent=2)
        os.replace(tmp, path)
        try:
            os.chmod(path, 0o600)     # 里面有明文家庭码
        except Exception:
            pass
        return True
    except Exception as e:
        print('save_family error: %s' % e, flush=True)
        return False


def family_members():
    """所有家庭的成员 → {deviceId: role}（1 秒缓存，避免每个请求都读一遍目录）"""
    now = time.time()
    cached = _members_cache['data']
    if cached is not None and now - _members_cache['at'] < 1.0:
        return cached
    members = {}
    for fam in families().values():
        for it in (fam.get('devices') or []):
            if isinstance(it, dict):
                dev = safe_id(str(it.get('deviceId') or ''))
                if dev:
                    members[dev] = str(it.get('role') or 'member')
    _members_cache['data'] = members
    _members_cache['at'] = now
    return members


def family_role(device_id):
    dev = safe_id(device_id or '')
    _, role = family_by_device(dev)
    return role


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


_META_LOCK = threading.Lock()


def write_meta(device: str, meta: dict):
    """原子写 device.json。

    原来是直接 open('w') 覆盖：/report 正在写、/list 同时在读时，
    会读到半个 JSON → json.load 失败 → read_meta 返回 {} → 设备名/机型全空。
    用户看到的就是"设备名字突然没了"。改成写临时文件再 os.replace。
    """
    d = os.path.join(DATA, device)
    try:
        os.makedirs(d, exist_ok=True)
        path = os.path.join(d, 'device.json')
        tmp = path + '.tmp'
        with _META_LOCK:
            with open(tmp, 'w', encoding='utf-8') as f:
                json.dump(meta, f, ensure_ascii=False)
            os.replace(tmp, path)
    except Exception as e:
        print('write_meta error: %s' % e, flush=True)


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


def device_label(device_id: str) -> str:
    """一台设备显示什么名字 —— 全站唯一口径。

    以前三套名字各写各的：手机自报的 deviceName、家庭里的 name、机型 model，
    于是同一台机器在日志页、远程页、家庭页叫三个名字，甚至出现
    "我的设备叫《老王太太家》"（创建家庭时把家庭名写进了设备名）。

    现在的优先级：
      1. 家庭别名 —— 家属专门起的（"爷爷的手机"），但**不能等于家庭名**（那是污染）
      2. 设备自报/改过的名字 deviceName —— 同样排除等于家庭名的情况
      3. 机型 model
      4. "未命名设备"
    """
    dev = safe_id(device_id or '')
    if not dev:
        return ''
    meta = read_meta(dev)
    fam, _role = family_by_device(dev)
    fam_name = label((fam or {}).get('name'), 20)
    if fam:
        for it in (fam.get('devices') or []):
            if isinstance(it, dict) and safe_id(str(it.get('deviceId') or '')) == dev:
                alias = label(it.get('name'), 40)
                if alias and alias != fam_name and alias not in ('我', '我的手机'):
                    return alias
                break
    n = label(meta.get('deviceName'), 40)
    if n and n != fam_name:
        return n
    return label(meta.get('model'), 40) or '未命名设备'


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


def dir_size_bytes(path):
    total = 0
    try:
        for root, _dirs, files in os.walk(path):
            for f in files:
                try:
                    total += os.path.getsize(os.path.join(root, f))
                except OSError:
                    pass
    except OSError:
        pass
    return total


def disk_free_mb(path='/'):
    try:
        st = os.statvfs(path)
        return (st.f_bavail * st.f_frsize) / (1024 * 1024)
    except Exception:
        return 999999


def disk_guard_ok():
    """磁盘还剩多少？低于下限就拒绝写入，并每分钟在服务日志里喊一次。"""
    free = disk_free_mb(DATA)
    if free >= DISK_MIN_MB:
        return True
    now = time.time()
    if now - _disk_warn_at[0] > 60:
        _disk_warn_at[0] = now
        print('!! 磁盘剩余 %.0f MB，低于 %d MB 下限，暂停接收日志' % (free, DISK_MIN_MB), flush=True)
    return False


_PRUNE_LAST = [0.0]
_PRUNE_LOCK = threading.Lock()


def prune_old(force=False):
    """删掉超过 KEEP_DAYS 的文件；总大小超 MAX_DATA_MB 时再删最老的。

    节流 5 分钟：这个函数会 os.walk 整个 data 目录并对每个文件算大小，
    而它挂在 /report 上——9 台设备每台每 30 秒一次，不节流就是持续全盘扫。
    """
    now = time.time()
    with _PRUNE_LOCK:
        if not force and now - _PRUNE_LAST[0] < 300:
            return
        _PRUNE_LAST[0] = now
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


    # ---------- 调用者身份 ----------

    def _caller(self):
        """
        解析"谁在调"：
          super   设备号命中 supreme.json → 跨家庭全权
          family  家庭密钥正确 → 只能用本家庭
          其他    旧版/陌生人/无密钥
        注意：设备号只在这里比对，**从不返回给任何接口**。
        """
        dev = safe_id(self.headers.get('X-TS-Device', '') or '')
        if dev == 'unknown':
            dev = ''
        fam_id = (self.headers.get('X-TS-Family', '') or '').strip()
        key = (self.headers.get('X-TS-Family-Key', '') or '').strip()
        ver = (self.headers.get('X-TS-Version', '') or '').strip()
        sup = bool(dev) and dev in supreme_ids()
        if sup:
            note_super_access(dev, self.address_string())

        fam = None
        role = ''
        if fam_id and key:
            cand = families().get(safe_id(fam_id))
            if cand and key and key in (cand.get('key'), cand.get('keyPlain')):
                # 密钥对还不够：**必须确认这台设备真的在名单里**。
                # 否则"退出家庭/被移除"之后，密钥还在手机上，仍能看日志。
                for it in (cand.get('devices') or []):
                    if isinstance(it, dict) and safe_id(str(it.get('deviceId') or '')) == dev:
                        fam = cand
                        role = str(it.get('role') or 'admin')
                        break
        return {
            'device': dev,
            'version': ver,
            'super': sup,
            'family': fam,
            'familyId': (fam or {}).get('familyId', ''),
            'role': role,
            'hasKey': bool(fam),
        }

    def _caller_cached(self):
        c = getattr(self, '_cached_caller', None)
        if c is None:
            c = self._caller()
            self._cached_caller = c
        return c

    def _family_device_ids(self, fam):
        out = set()
        for it in ((fam or {}).get('devices') or []):
            if isinstance(it, dict):
                v = safe_id(str(it.get('deviceId') or ''))
                if v:
                    out.add(v)
        return out

    def _allows_device(self, device):
        """这次调用能不能碰这台设备。影子模式下永远 True（只是记账）。"""
        c = self._caller_cached()
        if c['super']:
            return True
        if FAMILY_MODE != 'enforce':
            return True                       # 影子阶段：只看不拦
        if c['family'] is None:
            return False
        return safe_id(device or '') in self._family_device_ids(c['family'])

    def _admin_blocked(self):
        """enforce 下：既不是超管、又没有有效家庭密钥 → 管理接口一律拒绝。"""
        if FAMILY_MODE != 'enforce':
            return None
        c = self._caller_cached()
        if c['super'] or c['family'] is not None:
            return None
        return {'ok': False, 'error': 'admin_requires_family',
                'message': '管理功能需要先创建或加入家庭（App 设置 → 家庭）'}

    # ---------- 家庭影子判定（只记录，不拦截） ----------

    def _family_gate(self, method, path):
        """
        影子模式：算出"如果开启家庭校验，这次请求会不会被拦"，只记账。
        **返回值本阶段一律忽略**——enforce 阶段才会真正用。
        任何异常都不能影响原请求。
        """
        try:
            if FAMILY_MODE == 'off':
                return None
            route = (method, path)
            if route in CONTROL_ROUTES or route not in ADMIN_ROUTES:
                return None     # 被控路径由各处理器自己记账，永不拦
            self._cached_caller = None      # 每个请求重新算一次
            c = self._caller_cached()
            device = self._device_arg() or ''
            verdict, reason = 'would_allow', 'ok'
            if not c['super']:
                if not c['hasKey']:
                    verdict, reason = 'would_deny', 'no_family_key'
                elif device and not self._allows_device(device):
                    verdict, reason = 'would_deny', 'device_not_in_family'
                elif c['version'] and c['version'].isdigit() and int(c['version']) < MIN_ADMIN_CODE:
                    verdict, reason = 'would_deny', 'version_too_old'
            if os.environ.get('TS_DEBUG_GATE'):
                print('GATE %s %s dev=%r super=%s hasKey=%s fam=%s role=%s ver=%s -> %s/%s'
                      % (method, path, device, c['super'], c['hasKey'],
                         c['familyId'], c['role'], c['version'], verdict, reason), flush=True)
            dryrun_note('admin', device, verdict, reason,
                        route='%s %s' % route,
                        extra={'super': c['super'], 'version': c['version']} if c['super'] else None)
            if FAMILY_MODE == 'enforce' and verdict == 'would_deny':
                if reason == 'version_too_old':
                    return {'ok': False, 'error': 'admin_requires_upgrade',
                            'message': '这台手机的版本太旧，管理功能需要 1.2.0 及以上'}
                if reason == 'device_not_in_family':
                    return {'ok': False, 'error': 'device_not_in_family',
                            'message': '这台设备不在你的家庭里'}
                return {'ok': False, 'error': 'admin_requires_family',
                        'message': '管理功能需要先创建或加入家庭（App 设置 → 家庭）'}
        except Exception as e:
            print('family gate error: %s' % e, flush=True)
            return None

    def _body_device(self, payload, key='device'):
        """从请求体取设备号；非法（空 / `..` / 过滤后成了 unknown）一律返回 ''。

        调用方拿到空串就回 400 —— 绝不把非法值拼进路径。
        """
        v = str((payload or {}).get(key) or '').strip()
        if not v:
            return ''
        dev = safe_id(v)
        return '' if dev == 'unknown' else dev

    def _device_arg(self):
        qs = parse_qs(urlparse(self.path).query)
        raw = (qs.get('device') or [''])[0]
        if not str(raw or '').strip():
            return ''
        dev = safe_id(raw)
        return '' if dev == 'unknown' else dev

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
        # 必须每个请求重置：BaseHTTPRequestHandler 在 keep-alive 下复用同一实例，
        # 不重置就会沿用**上一个请求**的身份。原来只在 _family_gate 里重置，
        # 而 /report、GET /remote、GET /catalog 根本不走 gate → 身份串味。
        self._cached_caller = None
        if not self._authed():
            return self._json(401, {'ok': False, 'error': 'unauthorized'})
        _deny = self._family_gate('POST', path)
        if _deny:
            return self._json(403, _deny)

        if path == '/family/create':
            return self._family_create()
        if path == '/family/join':
            return self._family_join()
        if path == '/family/addDevice':
            return self._family_add_device()
        if path == '/family/removeDevice':
            return self._family_remove_device()
        if path == '/family/leave':
            return self._family_leave()

        if path == '/rename':
            payload = self._read_json()
            if not isinstance(payload, dict):
                return self._json(400, {'ok': False, 'error': 'bad json'})
            device = self._body_device(payload)
            name = label(payload.get('name'), 40)
            if not device:
                return self._json(400, {'ok': False, 'error': 'bad device'})
            if not self._allows_device(device):
                return self._json(403, {'ok': False, 'error': 'device_not_in_family',
                                        'message': '这台设备不在你的家庭里'})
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
            device = self._body_device(payload, 'deviceId')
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
            device = self._body_device(payload, 'deviceId')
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

        raw_dev = str(payload.get('deviceId') or '').strip()
        device = safe_id(raw_dev) if raw_dev else ''
        if not device or device == 'unknown':
            return self._json(400, {'ok': False, 'error': 'bad device'})

        # 磁盘/容量保护：宁可丢日志，也不能把服务器写满
        if not disk_guard_ok():
            return self._json(507, {'ok': False, 'error': 'disk_full',
                                    'message': '服务器空间不足，暂停接收日志'})
        dryrun_note('control', device,
                    'would_allow' if family_role(device) else 'would_deny',
                    'in_family' if family_role(device) else 'not_in_family', route='POST /report')
        entries = payload.get('entries') or []
        if not isinstance(entries, list):
            return self._json(400, {'ok': False, 'error': 'bad entries'})
        # 单次最多 2000 条：正常一批几十条，8MB 请求体能塞几万条，
        # 逐条 json.dumps 会把这个线程拖住。
        entries = entries[:2000]

        # 老版本用随机设备号；升级后同一台手机换成稳定号。
        # App 会把这些旧号一起报上来，这里把旧号的日志并进新号，
        # 日志页上就不会出现"同一台手机两条记录"。
        legacy = payload.get('legacyIds') or []
        merged = 0
        if isinstance(legacy, list):
            for old in legacy[:10]:
                merged += merge_device(safe_id(old), device)

        # 单设备单日超过上限就丢新条目：返回 200（带 dropped），
        # 让客户端别再重试，免得越写越满。
        day_path = os.path.join(DATA, device, datetime.now().strftime('%Y-%m-%d') + '.jsonl')
        try:
            if os.path.exists(day_path) and \
                    os.path.getsize(day_path) > MAX_DEVICE_DAY_MB * 1024 * 1024:
                return self._json(200, {'ok': True, 'saved': 0, 'merged': 0,
                                        'dropped': len(entries),
                                        'note': 'device_day_limit_reached'})
        except OSError:
            pass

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
        # 必须每个请求重置：BaseHTTPRequestHandler 在 keep-alive 下复用同一实例，
        # 不重置就会沿用**上一个请求**的身份。原来只在 _family_gate 里重置，
        # 而 /report、GET /remote、GET /catalog 根本不走 gate → 身份串味。
        self._cached_caller = None
        if not self._authed():
            return self._json(401, {'ok': False, 'error': 'unauthorized'})
        _deny = self._family_gate('PUT', path)
        if _deny:
            return self._json(403, _deny)
        # ---- 家属下发远程指令 ----
        # 设备每 10 秒轮询一次 /remote，拿到 id 比上次大的就执行。
        # 只支持两种动作：resume（回到某书某回某秒）/ pause（先停下）。
        if path == '/remote':
            payload = self._read_json()
            if not isinstance(payload, dict):
                return self._json(400, {'ok': False, 'error': 'bad json'})
            device = self._body_device(payload)
            if not device:
                return self._json(400, {'ok': False, 'error': 'bad device'})
            # 关键：设备号在请求体里，_family_gate 只看 URL 参数抓不到，
            # 这里必须再按家庭作用域判一次，否则家庭成员能操控任意手机。
            if not self._allows_device(device):
                return self._json(403, {'ok': False, 'error': 'device_not_in_family',
                                        'message': '这台设备不在你的家庭里'})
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

        c = self._caller_cached()
        fam = c['family'] if isinstance(c.get('family'), dict) else None
        if fam is not None:
            fam['catalog'] = clean
            fam['catalogAt'] = int(time.time() * 1000)
            if not save_family(fam):
                return self._json(500, {'ok': False, 'error': 'write failed'})
            print('family catalog updated: %s %d items' % (fam.get('familyId'), len(clean)), flush=True)
            return self._json(200, {'ok': True, 'scope': 'family', 'count': len(clean),
                                    'updatedAt': fam['catalogAt']})
        doc = write_catalog(clean)
        print('catalog updated (global): %d items' % len(clean), flush=True)
        return self._json(200, {'ok': True, 'scope': 'default', 'count': len(clean),
                                'updatedAt': doc['updatedAt']})

    def do_DELETE(self):
        path = urlparse(self.path).path
        # 必须每个请求重置：BaseHTTPRequestHandler 在 keep-alive 下复用同一实例，
        # 不重置就会沿用**上一个请求**的身份。原来只在 _family_gate 里重置，
        # 而 /report、GET /remote、GET /catalog 根本不走 gate → 身份串味。
        self._cached_caller = None
        if not self._authed():
            return self._json(401, {'ok': False, 'error': 'unauthorized'})
        _deny = self._family_gate('DELETE', path)
        if _deny:
            return self._json(403, _deny)
        if path != '/device':
            return self._json(404, {'ok': False, 'error': 'not found'})
        device = self._device_arg()
        if not device:
            return self._json(400, {'ok': False, 'error': 'bad device'})
        # 删日志是破坏性操作：只允许超管和家庭创建者。
        # 原来 admin（用家庭码加入的人）也能删，误点就把老人的收听历史清空了，
        # 家属再想"恢复到误触之前"就没数据了。
        c = self._caller_cached()
        if not c['super'] and c['role'] != 'owner':
            return self._json(403, {'ok': False, 'error': 'owner_only',
                                    'message': '只有家庭的创建者能删除日志'})
        d = os.path.join(DATA, device)
        if not os.path.isdir(d):
            return self._json(200, {'ok': True, 'removed': False})
        shutil.rmtree(d, ignore_errors=True)
        print('device removed: %s' % device, flush=True)
        return self._json(200, {'ok': True, 'removed': True})

    def do_GET(self):
        path = urlparse(self.path).path
        # 必须每个请求重置：BaseHTTPRequestHandler 在 keep-alive 下复用同一实例，
        # 不重置就会沿用**上一个请求**的身份。原来只在 _family_gate 里重置，
        # 而 /report、GET /remote、GET /catalog 根本不走 gate → 身份串味。
        self._cached_caller = None
        if not self._authed():
            return self._json(401, {'ok': False, 'error': 'unauthorized'})
        _deny = self._family_gate('GET', path)
        if _deny:
            return self._json(403, _deny)

        if path == '/family/summary':
            return self._family_summary()
        if path == '/family/me':
            return self._family_me()
        if path == '/list':
            return self._list()
        if path == '/catalog':
            return self._catalog_get()
        if path == '/state':
            device = self._device_arg()
            if not device:
                return self._json(400, {'ok': False, 'error': 'bad device'})
            if not self._allows_device(device):
                return self._json(403, {'ok': False, 'error': 'device_not_in_family',
                                        'message': '这台设备不在你的家庭里'})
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
            return self._json(200, {
                'ok': True,
                'devices': len([d for d in os.listdir(DATA)
                                if os.path.isdir(os.path.join(DATA, d))]) if os.path.isdir(DATA) else 0,
                'dataMb': round(dir_size_bytes(DATA) / (1024 * 1024), 1),
                'diskFreeMb': int(disk_free_mb(DATA)),
            })
        return self._json(404, {'ok': False, 'error': 'not found'})

    # ---------- 家庭（v2） ----------

    def _family_create(self):
        """创建家庭：返回 8 位家庭码 + 家庭密钥（只回这一次，之后凭码再加入）。"""
        payload = self._read_json()
        if not isinstance(payload, dict):
            return self._json(400, {'ok': False, 'error': 'bad json'})
        device = self._body_device(payload, 'deviceId')
        if not device:
            return self._json(400, {'ok': False, 'error': 'bad device'})
        fam_exist, _ = family_by_device(device)
        if fam_exist:
            return self._json(409, {'ok': False, 'error': 'already_in_family',
                                    'familyId': fam_exist.get('familyId')})
        import secrets as _secrets
        fam = {
            'familyId': 'f_' + _secrets.token_hex(4),
            'name': label(payload.get('name'), 20) or '我的家',
            'code': norm_code(gen_family_code()),
            'key': gen_token(32),
            'createdAt': int(time.time() * 1000),
            # 别名留空：显示时统一走 device_label（设备自己上报的名字 / 机型）。
            # 1.2.4 起不再把"家庭名"或"我"写进来 —— 那正是名字混乱的来源。
            'devices': [{
                'deviceId': device,
                'role': 'owner',
                'name': '',
                'addedAt': int(time.time() * 1000),
            }],
        }
        if not save_family(fam):
            return self._json(500, {'ok': False, 'error': 'write failed'})
        meta = read_meta(device)
        meta['familyId'] = fam['familyId']
        if not label(meta.get('deviceName'), 40):
            # 只用它填 meta（设备自报名），**不当家庭别名**
            given = label(payload.get('deviceLabel'), 40)
            if given and given != label(fam.get('name'), 20):
                meta['deviceName'] = given
        write_meta(device, meta)
        print('family created: %s by %s' % (fam['familyId'], device), flush=True)
        return self._json(200, {'ok': True, 'familyId': fam['familyId'],
                                'name': fam['name'], 'code': fam['code'],
                                'key': fam['key'], 'role': 'owner'})

    def _family_join(self):
        ip = self.address_string()
        now = time.time()
        with _JOIN_LOCK:
            cell = _join_fail.get(ip) or {'n': 0, 'until': 0.0}
            if cell['until'] > now:
                left = int(cell['until'] - now) + 1
                return self._json(429, {'ok': False, 'error': 'too_many_attempts',
                                        'retryAfterSec': left,
                                        'message': '家庭码输错太多次，%d 秒后再试' % left})
            _join_fail[ip] = cell
        payload = self._read_json()
        if not isinstance(payload, dict):
            return self._json(400, {'ok': False, 'error': 'bad json'})
        code = (label(payload.get('code'), 32) or '').strip()
        device = self._body_device(payload, 'deviceId')
        if not code or not device:
            return self._json(400, {'ok': False, 'error': 'bad code or device'})
        fam = family_by_code(code)
        if not fam:
            # 错一次记一次；累计 10 次锁 60 秒，挡住暴力试码
            with _JOIN_LOCK:
                cell = _join_fail.get(ip) or {'n': 0, 'until': 0.0}
                cell['n'] += 1
                if cell['n'] >= JOIN_MAX_FAILS:
                    cell['n'] = 0
                    cell['until'] = now + JOIN_LOCK_SEC
                    print('join locked: %s 错码 %d 次，锁 %d 秒' % (ip, JOIN_MAX_FAILS, JOIN_LOCK_SEC), flush=True)
                _join_fail[ip] = cell
            print('join failed: bad code from %s (%s)' % (device, ip), flush=True)
            return self._json(404, {'ok': False, 'error': 'code_not_found'})
        other, _ = family_by_device(device)
        if other and other.get('familyId') != fam.get('familyId'):
            return self._json(409, {'ok': False, 'error': 'already_in_other_family'})
        arr = fam.setdefault('devices', [])
        for it in arr:
            if isinstance(it, dict) and safe_id(str(it.get('deviceId') or '')) == device:
                break
        else:
            arr.append({'deviceId': device, 'role': 'admin',
                        'name': '',          # 别名留空，显示走 device_label
                        'addedAt': int(time.time() * 1000)})
        if not save_family(fam):
            return self._json(500, {'ok': False, 'error': 'write failed'})
        with _JOIN_LOCK:
            _join_fail.pop(ip, None)      # 输对了，清掉失败计数
        # 记下"谁在什么时候用码加入"：家庭码长期有效，万一被转发，
        # 至少能从这条记录看出多了一台不该有的设备。
        try:
            joins = fam.setdefault('joins', [])
            joins.append({'at': int(time.time() * 1000), 'device': device, 'ip': ip})
            fam['joins'] = joins[-50:]
            save_family(fam)
        except Exception:
            pass
        meta = read_meta(device)
        meta['familyId'] = fam['familyId']
        if not label(meta.get('deviceName'), 40):
            given = label(payload.get('deviceLabel'), 40)
            if given:
                meta['deviceName'] = given
        write_meta(device, meta)
        return self._json(200, {'ok': True, 'familyId': fam['familyId'],
                                'name': fam.get('name'), 'key': fam.get('key'),
                                'role': 'admin'})

    def _family_me(self):
        c = self._caller_cached()
        fam = c['family'] if isinstance(c.get('family'), dict) else None
        # 不回显自己的设备号：界面上任何地方都不显示它（减少泄露面），
        # 接口也没必要给（客户端从 AppLog 就知道自己是谁）。
        out = {
            'ok': True,
            'super': bool(c['super']),
            'hasFamily': fam is not None,
        }
        if fam:
            members = []
            for it in (fam.get('devices') or []):
                if not isinstance(it, dict):
                    continue
                dev_id = safe_id(str(it.get('deviceId') or ''))
                members.append({
                    'deviceId': dev_id,
                    'role': str(it.get('role') or 'member'),
                    'name': device_label(dev_id),
                    'alias': label(it.get('name'), 40),
                    'addedAt': it.get('addedAt') or 0,
                })
            out.update({
                'familyId': fam.get('familyId'),
                'name': fam.get('name'),
                'role': c['role'],
                'members': members,
            })
            # 家庭码只给 owner（以及超管）看，避免成员手机被借走就泄露
            if c['role'] == 'owner' or c['super']:
                out['code'] = fam.get('code')
        return self._json(200, out)

    def _family_add_device(self):
        c = self._caller_cached()
        payload = self._read_json()
        if not isinstance(payload, dict):
            return self._json(400, {'ok': False, 'error': 'bad json'})
        device = self._body_device(payload)
        if not device:
            return self._json(400, {'ok': False, 'error': 'bad device'})
        role = label(payload.get('role'), 10) or 'member'
        if role not in ('admin', 'member'):
            role = 'member'
        name = label(payload.get('name'), 40)
        # **只有超管**能往家庭里加设备（2026-12-13 收紧）。
        #
        # 原来家庭成员也能加，配合"列出所有未归属设备"，等于开了个后门：
        # 任何人建个家庭，就能把别人的手机捞进来再操作它，家庭隔离形同虚设。
        # 加成员统一由服务器侧完成（家属找运维加，或换手机时由运维改 family.json）。
        if not c['super']:
            return self._json(403, {'ok': False, 'error': 'super_only',
                                    'message': '加设备需要在服务器侧完成'})
        fam = c['family'] if isinstance(c.get('family'), dict) else None
        if fam is None:
            fid = safe_id(payload.get('familyId'))
            fam = families().get(fid)
            if fam is None:
                return self._json(404, {'ok': False, 'error': 'family_not_found'})
        # 这台设备如果已经在别的家庭里，不能被这边"抢走"
        other, _role = family_by_device(device)
        if other is not None and other.get('familyId') != fam.get('familyId') and not c['super']:
            return self._json(409, {'ok': False, 'error': 'device_in_other_family',
                                    'message': '这台设备已经在别的家庭里'})
        arr = fam.setdefault('devices', [])
        for it in arr:
            if isinstance(it, dict) and safe_id(str(it.get('deviceId') or '')) == device:
                it['role'] = role
                if name:
                    it['name'] = name
                break
        else:
            arr.append({'deviceId': device, 'role': role, 'name': name,
                        'addedAt': int(time.time() * 1000)})
        if not save_family(fam):
            return self._json(500, {'ok': False, 'error': 'write failed'})
        meta = read_meta(device)
        meta['familyId'] = fam.get('familyId')
        write_meta(device, meta)
        print('family add: %s -> %s' % (device, fam.get('familyId')), flush=True)
        return self._json(200, {'ok': True, 'device': device, 'role': role,
                                'familyId': fam.get('familyId')})

    def _family_remove_device(self):
        c = self._caller_cached()
        payload = self._read_json()
        device = self._body_device(payload) if isinstance(payload, dict) else ''
        if not device:
            return self._json(400, {'ok': False, 'error': 'bad device'})
        fam = c['family'] if isinstance(c.get('family'), dict) else None
        if fam is None and not c['super']:
            return self._json(403, {'ok': False, 'error': 'admin_requires_family'})
        if fam is None:
            fam = families().get(safe_id((payload or {}).get('familyId')))
            if fam is None:
                return self._json(404, {'ok': False, 'error': 'family_not_found'})
        arr = fam.get('devices') or []
        target_role = ''
        for it in arr:
            if isinstance(it, dict) and safe_id(str(it.get('deviceId') or '')) == device:
                target_role = str(it.get('role') or 'member')
        if target_role == 'owner' and not c['super']:
            return self._json(403, {'ok': False, 'error': 'cannot_remove_owner'})
        if c['role'] == 'admin' and target_role == 'admin' and not c['super']:
            return self._json(403, {'ok': False, 'error': 'admin_cannot_remove_admin'})
        fam['devices'] = [it for it in arr
                          if not (isinstance(it, dict)
                                  and safe_id(str(it.get('deviceId') or '')) == device)]
        if not save_family(fam):
            return self._json(500, {'ok': False, 'error': 'write failed'})
        return self._json(200, {'ok': True, 'removed': device})

    def _family_leave(self):
        c = self._caller_cached()
        fam = c['family'] if isinstance(c.get('family'), dict) else None
        if fam is None:
            # 幂等：本来就不在家庭里，也回 200。
            # 原来是 400，客户端重试一次就弹"退出失败（HTTP 400）"，
            # 用户以为没退成功，其实第一次就已经退掉了。
            return self._json(200, {'ok': True, 'left': c['device'], 'already': True})
        dev = c['device']
        if not dev:
            return self._json(400, {'ok': False, 'error': 'bad device'})
        arr = fam.get('devices') or []
        for it in arr:
            if isinstance(it, dict) and safe_id(str(it.get('deviceId') or '')) == dev:
                if str(it.get('role') or '') == 'owner':
                    return self._json(403, {'ok': False, 'error': 'owner_cannot_leave'})
        fam['devices'] = [it for it in arr
                          if not (isinstance(it, dict)
                                  and safe_id(str(it.get('deviceId') or '')) == dev)]
        if not save_family(fam):
            return self._json(500, {'ok': False, 'error': 'write failed'})
        return self._json(200, {'ok': True, 'left': dev})

    def _family_summary(self):
        """诊断用：家庭、成员、未归属设备、影子统计。enforce 下要求家庭密钥或超管。"""
        c = self._caller_cached()
        if FAMILY_MODE == 'enforce' and not (c['super'] or c['family'] is not None):
            return self._json(403, {'ok': False, 'error': 'admin_requires_family'})
        members = family_members()
        unclaimed = []
        if os.path.isdir(DATA):
            for dev in sorted(os.listdir(DATA)):
                if not os.path.isdir(os.path.join(DATA, dev)) or dev in members:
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
        # 非超管只能看到自己家：否则一个家庭能列出**所有家庭的名字和成员数**
        fams = []
        for fam in families().values():
            if not c['super'] and fam.get('familyId') != c['familyId']:
                continue
            fams.append({
                'familyId': fam.get('familyId'),
                'name': fam.get('name'),
                'members': len(fam.get('devices') or []),
                'createdAt': fam.get('createdAt') or 0,
            })
        return self._json(200, {
            'ok': True,
            'mode': FAMILY_MODE,
            'minAdminCode': MIN_ADMIN_CODE,
            'supremeCount': len(supreme_ids()),
            'families': fams,
            'unclaimed': [] if not (c['super'] or FAMILY_MODE != 'enforce') else unclaimed,
            'dryrun': {'control': _dry['control'], 'admin': _dry['admin'][-50:]},
        })

    def _list(self):
        # 作用域：超管看全部；家庭成员只看本家庭；影子阶段照旧全给
        c = self._caller_cached()
        allowed = None
        if not c['super'] and c['family'] is not None and FAMILY_MODE == 'enforce':
            allowed = self._family_device_ids(c['family'])
        devices = []
        if os.path.isdir(DATA):
            for device in sorted(os.listdir(DATA)):
                d = os.path.join(DATA, device)
                if not os.path.isdir(d):
                    continue
                if allowed is not None and device not in allowed:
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
                    # name 是**唯一**显示名（家庭别名 > 自报名 > 机型），
                    # 客户端直接用这个，不要再自己拼 deviceName/model
                    'name': device_label(device),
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
        # 1.2.2：名录按家庭私有。家庭里存过自己的一份就用它，
        # 没存过就用服务器默认（= 全局那份）。
        c = self._caller_cached()
        fam = c['family'] if isinstance(c.get('family'), dict) else None
        if fam is not None:
            items = fam.get('catalog')
            if isinstance(items, list) and items:
                return self._json(200, {
                    'ok': True, 'scope': 'family',
                    'count': len(items), 'items': items,
                    'updatedAt': fam.get('catalogAt') or 0,
                })
            doc = read_catalog()
            return self._json(200, {
                'ok': True, 'scope': 'default',
                'version': doc.get('version') or 1,
                'updatedAt': doc.get('updatedAt') or '',
                'count': len(doc.get('items') or []),
                'items': doc.get('items') or [],
            })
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
        if not device:
            return self._json(400, {'ok': False, 'error': 'bad device'})
        if not self._allows_device(device):
            return self._json(403, {'ok': False, 'error': 'device_not_in_family',
                                    'message': '这台设备不在你的家庭里'})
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
        if not device:
            return self._json(400, {'ok': False, 'error': 'bad device'})
        if not self._allows_device(device):
            return self._json(403, {'ok': False, 'error': 'device_not_in_family',
                                    'message': '这台设备不在你的家庭里'})
        meta = read_meta(device)
        rows = list(iter_entries(device))
        rows.sort(key=lambda r: int(r.get('t') or 0))
        lines = [
            '# 听评书 设备日志（服务器导出）',
            '设备：%s（%s %s）' % (device_label(device),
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


    # 总量上限：把所有 .jsonl 按日期从老到新排，边删边看大小
    try:
        limit = MAX_DATA_MB * 1024 * 1024
        if dir_size_bytes(DATA) > limit:
            files = []
            for device in os.listdir(DATA):
                d = os.path.join(DATA, device)
                if not os.path.isdir(d):
                    continue
                for name in os.listdir(d):
                    if name.endswith('.jsonl'):
                        files.append((name[:10], os.path.join(d, name)))
            files.sort()
            for _day, path in files:
                if dir_size_bytes(DATA) <= limit * 0.9:
                    break
                try:
                    os.remove(path)
                except OSError:
                    pass
            print('data 目录超过 %d MB，已按日期删除最老的日志' % MAX_DATA_MB, flush=True)
    except Exception as e:
        print('prune size error: %s' % e, flush=True)

def main():
    if not TOKEN:
        raise SystemExit('请先设置 TS_LOG_TOKEN 环境变量')
    os.makedirs(DATA, exist_ok=True)
    srv = ThreadingHTTPServer(('127.0.0.1', PORT), Handler)
    print('listening on 127.0.0.1:%d, data=%s' % (PORT, DATA), flush=True)
    srv.serve_forever()


if __name__ == '__main__':
    main()
