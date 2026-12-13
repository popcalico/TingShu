"""家庭权限服务端自测（enforce 模式）。

一套脚本搞定：起服务 → 跑 20 条用例 → 收日志 → 关服务。
用 Windows 绝对路径，避免 MSYS/相对路径在子进程里失效。
"""
import json
import os
import shutil
import socket
import subprocess
import sys
import time
import urllib.request
import urllib.error

ROOT = r'E:\pingshu\src'
TMP = os.path.join(ROOT, 'build', 'srv_run')
PORT = 8896
BASE = 'http://127.0.0.1:%d' % PORT
TOK = 'tok'


def prepare():
    # 每次用新的临时目录，避免被安全钩子拦住删除
    import time as _t
    globals()['TMP'] = os.path.join(ROOT, 'build', 'srv_run_%d' % int(_t.time()))
    os.makedirs(globals()['TMP'], exist_ok=True)
    for d in ('data', 'state', 'remote', 'families', 'dryrun', 'www'):
        os.makedirs(os.path.join(globals()['TMP'], d), exist_ok=True)
    with open(os.path.join(TMP, 'supreme.json'), 'w', encoding='utf-8') as f:
        json.dump({'devices': ['dev_super'], 'note': 'test'}, f)


def start(mode='enforce'):
    env = dict(os.environ)
    env.update({
        'TS_LOG_TOKEN': TOK, 'TS_LOG_PORT': str(PORT),
        'TS_LOG_DIR': os.path.join(TMP, 'data'),
        'TS_STATE_DIR': os.path.join(TMP, 'state'),
        'TS_REMOTE_DIR': os.path.join(TMP, 'remote'),
        'TS_FAMILY_DIR': os.path.join(TMP, 'families'),
        'TS_SUPREME_FILE': os.path.join(TMP, 'supreme.json'),
        'TS_DRYRUN_DIR': os.path.join(TMP, 'dryrun'),
        'TS_CATALOG_PATH': os.path.join(TMP, 'catalog.json'),
        'TS_CATALOG_PUBLIC': os.path.join(TMP, 'www', 'recommend.json'),
        'TS_FAMILY_MODE': mode, 'TS_MIN_ADMIN_CODE': '49', 'TS_DEBUG_GATE': '1',
    })
    log = open(os.path.join(TMP, 'server.log'), 'w', encoding='utf-8')
    p = subprocess.Popen([sys.executable, os.path.join(ROOT, 'server', 'log_server.py')],
                         cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT)
    for _ in range(40):
        try:
            s = socket.create_connection(('127.0.0.1', PORT), timeout=0.3)
            s.close()
            return p
        except OSError:
            time.sleep(0.25)
    raise RuntimeError('server 起不来')


def call(method, path, body=None, hdr=None, expect=200, label=''):
    h = {'X-TS-Token': TOK, 'Content-Type': 'application/json'}
    h.update(hdr or {})
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(BASE + path, data=data, headers=h, method=method)
    try:
        r = urllib.request.urlopen(req, timeout=10)
        code, txt = r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        code, txt = e.code, e.read().decode()
    ok = code == expect
    j = None
    try:
        j = json.loads(txt)
    except Exception:
        pass
    print(('PASS' if ok else 'FAIL'), '%-6s %-30s %3d  %s' % (method, path.split('?')[0], code, label))
    if not ok:
        print('     ', txt[:160])
    return j


def main():
    prepare()
    p = start('enforce')
    try:
        # --- 1 无家庭 ---
        me = call('GET', '/family/me', hdr={'X-TS-Device': 'devA'}, label='未加入家庭')
        assert me and me['hasFamily'] is False
        call('GET', '/list', expect=403, label='无家庭不能看设备')
        call('POST', '/report', {'deviceId': 'devX', 'entries': [{'t': 1, 'k': 'app.start', 'm': 'x'}]},
             label='被控上报（永不拦）')

        # --- 2 创建家庭 ---
        fam = call('POST', '/family/create', {'deviceId': 'devA', 'name': '家'}, label='创建家庭')
        FID, CODE, KEY = fam['familyId'], fam['code'], fam['key']
        assert len(CODE) == 8, CODE
        assert CODE.isalnum(), CODE                      # 只留数字+字母
        assert any(c.isdigit() for c in CODE), CODE      # 至少一个数字
        assert any(c.isalpha() for c in CODE), CODE      # 至少一个字母
        assert CODE == CODE.upper(), CODE                # 统一大写存储
        print('     家庭码=%r 长度=%d 家庭=%s' % (CODE, len(CODE), FID))
        A = {'X-TS-Family': FID, 'X-TS-Family-Key': KEY, 'X-TS-Device': 'devA', 'X-TS-Version': '50'}
        me = call('GET', '/family/me', hdr=A, label='owner 看家庭')
        assert me['role'] == 'owner' and me.get('code') == CODE
        lst = call('GET', '/list', hdr=A, label='owner 看设备列表')
        print('      list =', json.dumps(lst, ensure_ascii=False)[:200])
        assert [d['deviceId'] for d in lst['devices']] == ['devA'], lst
        call('POST', '/family/create', {'deviceId': 'devA'}, expect=409, label='重复创建被拒')

        # --- 3 加入 + 成员管理 ---
        call('POST', '/family/join', {'code': CODE.lower(), 'deviceId': 'devB', 'deviceName': '老人机'},
             label='小写输入也能加入（不分大小写）')
        B = {'X-TS-Family': FID, 'X-TS-Family-Key': KEY, 'X-TS-Device': 'devB', 'X-TS-Version': '50'}
        call('POST', '/family/addDevice', {'device': 'devC', 'role': 'member', 'name': '姥姥'},
             hdr=A, expect=403, label='家庭成员加设备（应拒，防"捞别人手机"）')
        call('POST', '/family/addDevice',
             {'device': 'devC', 'role': 'member', 'name': '姥姥', 'familyId': FID},
             hdr={'X-TS-Device': 'dev_super', 'X-TS-Version': '50'}, label='超管加设备（唯一入口）')
        # 三台设备各上报一条，/list 应只看到本家庭 3 台
        for d in ('devA', 'devB', 'devC', 'devZ'):
            call('POST', '/report', {'deviceId': d, 'entries': [{'t': 1, 'k': 'app.start', 'm': 'x'}]})
        lst = call('GET', '/list', hdr=A, label='列表只含本家庭')
        ids = sorted(x['deviceId'] for x in lst['devices'])
        assert ids == ['devA', 'devB', 'devC'], ids
        call('GET', '/tail?device=devC', hdr=A, label='家庭内可看日志')
        call('GET', '/tail?device=devZ', hdr=A, expect=403, label='家庭外看不了日志')
        call('GET', '/state?device=devZ', hdr=A, expect=403, label='家庭外看不了状态')
        call('DELETE', '/device?device=devC', expect=403, label='无家庭不能删日志')

        # --- 3.5 越权回归：body 里的设备号（远程恢复/改名）也必须受家庭约束 ---
        call('PUT', '/remote', {'device': 'devZ', 'action': 'pause'},
             hdr=A, expect=403, label='给家庭外的手机下发指令（应拒）')
        call('PUT', '/remote', {'device': 'devC', 'action': 'pause'},
             hdr=A, label='给家庭内的手机下发指令')
        call('POST', '/rename', {'device': 'devZ', 'name': 'x'},
             hdr=A, expect=403, label='改家庭外设备的名字（应拒）')
        call('POST', '/family/addDevice', {'device': 'devB', 'role': 'member'},
             hdr=O, expect=409, label='把别家的设备抢进自己家（应拒）') if 'O' in dir() else None

        # --- 4 超管 ---
        S = {'X-TS-Device': 'dev_super', 'X-TS-Version': '50'}
        lst = call('GET', '/list', hdr=S, label='超管看全部设备')
        assert len(lst['devices']) >= 4, lst
        call('GET', '/tail?device=devZ', hdr=S, label='超管可看任意设备')
        call('GET', '/family/me', hdr=S, label='超管身份')

        # --- 5 版本门槛 ---
        OLD = {'X-TS-Family': FID, 'X-TS-Family-Key': KEY, 'X-TS-Device': 'devA', 'X-TS-Version': '41'}
        call('GET', '/list', hdr=OLD, expect=403, label='版本太低被拒')

        # --- 6 被控永不拦（陌生人） ---
        call('GET', '/remote?device=devZ', label='陌生人取指令（永远允许）')
        call('POST', '/remote/ack', {'deviceId': 'devZ', 'id': 0, 'ok': True, 'message': 'x'},
             label='陌生人回执（永远允许）')

        # --- 6.3 目录穿越与非法设备号（2026-12-13 安全审查） ---
        bad = {'ok': False}
        # admin（用家庭码加入）不能删本家庭设备日志：只有 owner/超管可以
        call('DELETE', '/device?device=devC', hdr=B, expect=403,
             label='admin 删本家庭设备日志（应拒，防误清收听历史）')
        call('DELETE', '/device?device=..', hdr=S, expect=400,
             label='device=.. 目录穿越（应 400）')
        call('GET', '/tail?device=..', hdr=A, expect=400, label='/tail 非法设备号（400）')
        call('GET', '/export?device=..', hdr=A, expect=400, label='/export 非法设备号（400）')
        call('PUT', '/remote', {'device': '..', 'action': 'pause'}, hdr=A, expect=400,
             label='body 里的 device=.. （400）')
        call('POST', '/report', {'deviceId': '..', 'entries': []}, expect=400,
             label='上报 deviceId=.. （400）')
        call('POST', '/state', {'deviceId': '..', 'state': {}}, expect=400,
             label='心跳 deviceId=.. （400）')

        # --- 6.4 候选设备接口已下线（会泄露"所有未归属设备"） ---
        call('GET', '/family/candidates', hdr=A, expect=404,
             label='候选设备接口已删（应 404）')
        # 家庭的 summary：非超管只能看到自己家
        summ = call('GET', '/family/summary', hdr=A, label='summary 只含自己家')
        assert len(summ.get('families') or []) <= 1, summ.get('families')

        # /list 的 name 字段：没有别名时回退到机型
        lst = call('GET', '/list', hdr=A, label='列表带统一显示名')
        assert all('name' in d for d in lst['devices']), lst['devices'][:1]

        # --- 6.5 名录按家庭私有 ---
        call('GET', '/catalog', hdr=A, label='家庭默认名录')
        put = call('PUT', '/catalog', {'items': [{'title': '自家名录唯一一条', 'author': 'x'}]},
                   hdr=A, label='写本家庭名录')
        assert put and put.get('scope') == 'family', put
        got = call('GET', '/catalog', hdr=A, label='读回本家庭名录')
        assert got and got.get('scope') == 'family' and got['items'][0]['title'] == '自家名录唯一一条', got
        # 别的家庭拿不到这份
        other = call('POST', '/family/create', {'deviceId': 'devOther', 'name': '别人家'},
                     label='另建一个家庭')
        O = {'X-TS-Family': other['familyId'], 'X-TS-Family-Key': other['key'],
             'X-TS-Device': 'devOther', 'X-TS-Version': '50'}
        d2 = call('GET', '/catalog', hdr=O, label='别的家庭看到的是默认名录')
        assert d2 and d2.get('scope') == 'default', d2

        # --- 6.8 家庭码输错锁定 ---
        codes = []
        for i in range(11):
            r = call('POST', '/family/join', {'code': 'WRONG' + str(i), 'deviceId': 'devBrute'},
                     expect=(404 if i < 10 else 429), label='错码第 %d 次' % (i + 1))
            codes.append(r)
        assert codes[-1] and codes[-1].get('error') == 'too_many_attempts', codes[-1]
        print('     锁定提示：', codes[-1].get('message'), '| retryAfterSec =', codes[-1].get('retryAfterSec'))

        # --- 7 退出家庭 ---
        call('POST', '/family/leave', hdr=B, label='成员退出家庭')
        call('GET', '/list', hdr=B, expect=403, label='退出后不能再看')
    finally:
        p.terminate()
        time.sleep(0.6)
        p.kill()
        try:
            logtxt = open(os.path.join(TMP, 'server.log'), encoding='utf-8', errors='replace').read()
            print('\n--- GATE ---')
            for l in logtxt.splitlines():
                if l.startswith('GATE'):
                    print(l)
        except Exception as e:
            print('读日志失败', e)
        try:
            logtxt = open(os.path.join(TMP, 'server.log'), encoding='utf-8', errors='replace').read()
            print('\n--- GATE ---')
            for l in logtxt.splitlines():
                if l.startswith('GATE'):
                    print(l)
        except Exception as e:
            print('读日志失败', e)
    log = open(os.path.join(TMP, 'server.log'), encoding='utf-8', errors='replace').read()
    gates = [l for l in log.splitlines() if l.startswith('GATE')]
    print('\n--- gate 判定（前 6 条）---')
    for l in gates[:6]:
        print(l)
    print('\n日志行数', len(log.splitlines()))


if __name__ == '__main__':
    main()
