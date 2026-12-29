"""Install or control the per-user AIUsageBar agent. Never run a shell."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

home = Path.home()
label = 'local.aiusagebar.guard'
domain = f'gui/{os.getuid()}'
service = domain + '/' + label
base = home/'Library/Application Support/AIUsageBar/guard'
plist = home/'Library/LaunchAgents'/(label+'.plist')
script = base/'resource_guard.py'
source = Path(__file__).with_name(script.name)
config = plistlib.dumps({
    'Label': label, 'RunAtLoad': True, 'StartInterval': 300,
    'ProcessType': 'Background', 'Nice': 10, 'LowPriorityIO': True,
    'ProgramArguments': ['/usr/bin/python3', '-I', '-B', str(script), '--apply'],
})


def write_file(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        tmp.write(data)
    os.replace(tmp.name, path)


def ctl(*args, check=True):
    return subprocess.run(['/bin/launchctl', *args], check=check, capture_output=True,
                          text=True, errors='replace', timeout=15)


def current():
    result = ctl('print', service, check=False)
    if result.returncode:
        if result.returncode == 113 and f'Could not find service "{label}"' in result.stderr:
            return None
        raise ValueError('unknown state')
    if ('path = ' + str(plist) + '\n' not in result.stdout or
            str(script) not in result.stdout or 'program = /usr/bin/python3\n' not in result.stdout):
        raise ValueError('conflict')
    return result.stdout


def validate():
    if not os.getuid():
        raise ValueError('root')
    for d in (base, plist.parent):
        if d.resolve() != d or (d.exists() and (d.stat().st_uid != os.getuid() or d.stat().st_mode & 0o022)):
            raise ValueError('unsafe path')
    for f in (plist, script):
        if f.is_symlink() or (f.exists() and (not f.is_file() or f.stat().st_uid != os.getuid()
                              or f.stat().st_nlink != 1 or f.stat().st_size > 1024*1024)):
            raise ValueError('unsafe file')
    if (plist.exists() and plist.read_bytes() != config) or (script.exists() and not plist.exists()):
        raise ValueError('conflict')


def godot_enabled():
    path = base/'godot.enabled'
    try:
        info = path.lstat()
    except FileNotFoundError:
        return False
    if (path.is_symlink() or not path.is_file() or info.st_uid != os.getuid() or info.st_mode & 0o077
            or info.st_nlink != 1 or info.st_size != 3 or path.read_bytes() != b'on\n'):
        raise ValueError('invalid Godot preference')
    return True


def manage(action):
    validate()
    job = current()
    if action == 'status':
        return
    if action in ('godot-on', 'godot-off'):
        # Never report a completed preference change during an in-flight cleanup.
        fd = os.open(base/'lock', os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, 'r+') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            enabled = godot_enabled()
            flag = base/'godot.enabled'
            if action == 'godot-on':
                if not job or not script.is_file() or script.read_bytes() != source.read_bytes():
                    raise ValueError('update guard first')
                if not enabled:
                    write_file(flag, b'on\n')
            elif enabled:
                flag.unlink()
        return
    if job and 'state = running' in job:
        raise ValueError('busy')
    if action == 'disable':
        if not plist.exists():
            raise ValueError('missing')
        ctl('disable', service)
        if job:
            ctl('bootout', service)
        return
    if action != 'enable':
        raise ValueError('action')
    os.umask(0o077)
    for d in (base, plist.parent):
        d.mkdir(parents=True, exist_ok=True)
    validate()
    created = not plist.exists()
    old_script = script.read_bytes() if script.exists() else None
    try:
        if not job:
            ctl('disable', service)
        write_file(script, source.read_bytes())
        write_file(plist, config)
        subprocess.run(['/usr/bin/plutil', '-lint', str(plist)], check=True, capture_output=True)
        ctl('enable', service)
        if job:
            ctl('kickstart', service)
        else:
            ctl('bootstrap', domain, str(plist))
    except (OSError, subprocess.SubprocessError):
        if not job:
            ctl('disable', service, check=False)
        if created and plist.is_file() and plist.read_bytes() == config:
            plist.unlink()
        if old_script is not None:
            write_file(script, old_script)
        elif created and script.is_file() and script.read_bytes() == source.read_bytes():
            script.unlink()
        raise


def read_records():
    status = base/'status.json'
    if not status.exists():
        return {}
    if (status.is_symlink() or not status.is_file() or status.stat().st_size > 1024*1024
            or status.stat().st_uid != os.getuid()):
        raise ValueError('invalid record')
    data = json.loads(status.read_text())
    if (not isinstance(data, dict) or not isinstance(data.get('history'), list)
            or not isinstance(data.get('last'), dict) or not isinstance(data.get('time'), (int, float))
            or not isinstance(data.get('pending'), dict) or not isinstance(data.get('disk'), dict)
            or not all(isinstance(x, (int, float)) for x in data['last'].values())):
        raise ValueError('invalid record')
    return data


def summary():
    validate()
    job = current()
    invalid = False
    try:
        data = read_records()
    except (ValueError, TypeError, OSError):
        data, invalid = {}, True
    try:
        godot = godot_enabled()
    except (OSError, ValueError):
        godot, invalid = False, True
    results = data.get('disk', {})
    recent = []
    for row in reversed(data.get('history', [])):
        if not isinstance(row, list) or not row or not isinstance(row[0], (int, float)):
            continue
        if len(row) == 2 and isinstance(row[1], list):
            count = sum(1 for item in row[1] if isinstance(item, list) and len(item) == 2 and item[1] == 'godot-qa')
            if count:
                recent.append([row[0], 'godot', count])
            if count < len(row[1]):
                recent.append([row[0], 'term', len(row[1]) - count])
        elif len(row) == 3:
            kind, value = row[1:]
            if kind in ('electron', 'uv') and isinstance(value, dict):
                value = value.get('files' if kind == 'electron' else 'free_delta', 0)
            if kind in ('npx', 'electron', 'uv') and isinstance(value, int):
                recent.append([row[0], kind, value])
    failed = bool(job and re.search(r'last exit code = [1-9]', job))
    return dict(enabled=bool(job), running=bool(job and 'state = running' in job),
                failed=failed or invalid, outdated=bool(job and (not script.exists() or script.read_bytes() != source.read_bytes())),
                godot=godot, godotPending=sum(1 for item in data.get('pending', {}).values()
                    if isinstance(item, dict) and isinstance(item.get('identity'), list) and item['identity'][:1] == ['godot-qa']),
                checked=data.get('time'), pending=len(data.get('pending', {})), history=recent[:8],
                results={k: v if isinstance(v, str) else 'ok' for k, v in results.items()},
                due=data.get('last', {}))


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('action', choices=['status', 'enable', 'disable', 'godot-on', 'godot-off'], nargs='?', default='status')
    action = parser.parse_args().action
    try:
        manage(action)
        info = summary()
        if action in ('godot-on', 'godot-off') and info['godot'] != (action == 'godot-on'):
            raise ValueError('Godot state')
        if action in ('enable', 'disable') and info['enabled'] != (action == 'enable'):
            raise ValueError('state')
        print(json.dumps(info))
    except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError):
        raise SystemExit('無法確認排程，請檢查背景項目、目錄權限與設定')
