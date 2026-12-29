"""AIUsageBar local resource guard. Defaults to read-only. macOS, Python 3.9+."""
import argparse
import ctypes
import datetime as dt
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess
import tempfile
import time

HOME = Path.home()
DATA = HOME / 'Library/Application Support/AIUsageBar/guard'
DAY = 86400
UV = '/opt/homebrew/bin/uv'
ENV = {'HOME': str(HOME), 'PATH': '/usr/bin:/bin:/usr/sbin:/sbin:' + str(HOME/'.local/bin'),
       'LC_ALL': 'C', 'UV_PYTHON_DOWNLOADS': 'never'}
QEMU = HOME/'Library/Android/sdk/emulator/qemu/darwin-aarch64/qemu-system-aarch64-headless'
UID = os.getuid()
GODOT = Path('/Applications/Godot.app/Contents/MacOS/Godot')


def run(*cmd, timeout=15):
    return subprocess.run(cmd, cwd='/', env=ENV, timeout=timeout, check=True,
                          capture_output=True, text=True, errors='replace').stdout


def private_dir(path):
    s = path.lstat()
    return (stat.S_ISDIR(s.st_mode) and s.st_uid == UID and not s.st_mode & 0o022
            and path.resolve() == path and s.st_dev == HOME.stat().st_dev)


def process_list():
    lines = run('/bin/ps', '-U', str(UID), '-o', 'pid=,comm=').splitlines()
    procs = {int(p): Path(c) for p, c in (line.split(None, 1) for line in lines)}
    if os.getpid() not in procs:
        raise RuntimeError('missing process list')
    return procs


def arguments(pid, check_uv=False):
    # Only inspect a prefiltered process. Never serialize the environment.
    buf = ctypes.create_string_buffer(1048576)
    n = ctypes.c_size_t(len(buf))
    if ctypes.CDLL(None).sysctl((ctypes.c_int * 3)(1, 49, pid), 3, buf,
                                ctypes.byref(n), None, 0) != 0:
        raise OSError('process exited or inaccessible')
    raw = buf.raw[:n.value]
    argc = int.from_bytes(raw[:4], 'little')
    fields = raw[raw.index(b'\0', 4):].lstrip(b'\0').split(b'\0')
    selected = {}
    if check_uv:
        root = HOME/'.cache/uv'
        for field in fields[argc:]:
            k, _, v = field.partition(b'=')
            if k in (b'VIRTUAL_ENV', b'PATH', b'PYTHONPATH', b'PYTHONHOME'):
                for directory in os.fsdecode(v).split(':'):
                    if directory.startswith('/') and root in Path(directory).resolve().parents:
                        return True
        return any(str(root) in os.fsdecode(a) for a in fields[:argc])
    for field in fields[argc:]:
        k, _, v = field.partition(b'=')
        if k in (b'CODEX_THREAD_ID', b'ANDROID_AVD_HOME', b'AIUSAGEBAR_KEEP', b'AIUSAGEBAR_QA'):
            selected[k.decode()] = os.fsdecode(v)
    return list(map(os.fsdecode, fields[:argc])), selected


def closed_task(thread, started, now):
    if not re.fullmatch(r'[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}', thread):
        return False
    matches = list((HOME/'.codex/sessions').glob('????/??/??/rollout-*-' + thread + '.jsonl'))
    if len(matches) != 1:
        return False
    path = matches[0]
    s = path.lstat()
    if not stat.S_ISREG(s.st_mode) or s.st_uid != UID or now - s.st_mtime < 1800:
        return False
    with path.open('rb') as f:
        f.seek(max(0, s.st_size - 524288))
        if f.tell():
            f.readline(524288)
        tail = f.read(524289)
    if not tail.endswith(b'\n'):
        return False
    for line in reversed(tail.splitlines()):
        entry = json.loads(line)
        if entry['type'] != 'event_msg':
            continue
        event = entry['payload']['type']
        if event in ('task_started', 'user_message'):
            return False
        if event in ('task_complete', 'turn_aborted'):
            end = dt.datetime.fromisoformat(entry['timestamp'].replace('Z', '+00:00')).timestamp()
            return started <= end <= now - 1800
    return False


def godot_job(args):
    # Match bounded regression runners, never a general engine invocation.
    options = {}
    pos = 1
    while pos < len(args):
        arg = args[pos]
        pos += 1
        if arg in options:
            return None
        if arg == '--headless':
            options[arg] = True
        elif arg in ('--path', '--main-pack', '--script', '--log-file', '--fixed-fps', '--audio-driver'):
            if pos == len(args) or not args[pos] or args[pos].startswith('-'):
                return None
            options[arg] = args[pos]
            pos += 1
        else:
            return None
    if (not options.get('--headless') or ('--path' in options) == ('--main-pack' in options)
            or not re.fullmatch(r'[1-9]\d{0,2}', options.get('--fixed-fps', ''))
            or options.get('--audio-driver', 'Dummy') != 'Dummy'):
        return None
    script = Path(options.get('--script', ''))
    log = Path(options.get('--log-file', ''))
    if (script.is_absolute() and script.suffix == '.gd' and script.parent.name == 'tests'
            and log.is_absolute() and log.suffix == '.log' and script.parent in log.parents):
        return script, log
    return None


def godot_activity(pid, args, now):
    flag = DATA/'godot.enabled'
    consent = flag.lstat()
    if (not stat.S_ISREG(consent.st_mode) or consent.st_uid != UID or consent.st_size != 3 or consent.st_nlink != 1
            or consent.st_mode & 0o077 or flag.read_bytes() != b'on\n'):
        return None
    buf = ctypes.create_string_buffer(4096)
    if (ctypes.CDLL('/usr/lib/libproc.dylib').proc_pidpath(pid, buf, len(buf)) <= 0
            or Path(os.fsdecode(buf.value)) != GODOT):
        return None
    script, log = godot_job(args)
    files = run('/usr/sbin/lsof', '-nP', '-a', '-p', str(pid), '-Fftn').splitlines()
    if ('n' + str(log) not in files or any(t in files for t in ('tIPv4', 'tIPv6', 'tunix', 'tPIPE', 'tFIFO'))):
        return None
    if set(run('/usr/sbin/lsof', '-nP', '-t', str(log)).split()) != {str(pid)}:
        return None
    if str(pid) in run('/bin/ps', '-ax', '-o', 'ppid=').split():
        return None
    parent, tty, cpu, state = run('/bin/ps', '-p', str(pid), '-o', 'ppid=,tdev=,time=,stat=').split()
    if parent != '1' or tty != '??' or not state.startswith(('S', 'I')):
        return None
    for path in (script, log):
        info = path.lstat()
        if (not stat.S_ISREG(info.st_mode) or path.resolve() != path or info.st_uid != UID
                or info.st_nlink != 1 or max(info.st_mtime, info.st_ctime) > now - 1800):
            return None
    latest = flag.lstat()
    if latest.st_ino != consent.st_ino or latest.st_ctime_ns != consent.st_ctime_ns:
        return None
    # Rechecking after any CPU or log activity restarts the entire observation window.
    return [cpu, info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, consent.st_ctime_ns]


def target(exe, args, env):
    if 'AIUSAGEBAR_KEEP' in env:
        return None
    if exe.name.lower() == 'godot':
        return 'godot-qa' if godot_job(args) else None
    if env.get('AIUSAGEBAR_QA') != 'exclusive':
        return None
    if exe == QEMU and '-no-window' in args and '-no-snapshot' in args and '-avd' in args:
        name = args[args.index('-avd') + 1]
        root = env.get('ANDROID_AVD_HOME', '')
        if (re.fullmatch(r'[A-Za-z0-9_-]+(?:QA|Test)', name)
                and re.fullmatch(r'/(?:private/)?tmp/[A-Za-z0-9_.-]*(?:qa|test)[A-Za-z0-9_.-]+', root, re.I)):
            return 'android-qa'
    if (re.fullmatch(r'python(?:3(?:\.\d+)?)?', exe.name, re.I)
            and len(args) == 8 and args[1:3] == ['-m', 'http.server']
            and args[3].isdigit() and args[4:] == ['--bind', '127.0.0.1', '--directory',
                                                    'app/src/main/assets/game']):
        return 'game-preview'
    return None


def identify(pid, exe, now):
    command = ('/bin/ps', '-p', str(pid), '-o', 'uid=,lstart=,comm=')
    meta = run(*command).split(None, 6)
    if int(meta[0]) != UID or Path(meta[6].strip()) != exe:
        return None
    started = time.mktime(time.strptime(' '.join(meta[1:6]), '%a %b %d %H:%M:%S %Y'))
    if exe != QEMU and exe.name.lower() != 'godot' and ' -m http.server ' not in run(
            '/bin/ps', '-ww', '-p', str(pid), '-o', 'command='):
        return None
    args, env = arguments(pid)
    kind = target(exe, args, env)
    thread = env.get('CODEX_THREAD_ID', '')
    if not kind or not closed_task(thread, started, now):
        return None
    if kind == 'godot-qa':
        activity = godot_activity(pid, args, now)
        if not activity or run(*command).split(None, 6) != meta or not closed_task(thread, started, now):
            return None
        return [kind, int(started), thread, activity]
    files = run('/usr/sbin/lsof', '-nP', '-p', str(pid), '-Fn')
    if kind == 'game-preview':
        if re.search(r'^n127\.0\.0\.1:\d+->', files, re.M) or '\nn127.0.0.1:' + args[3] + '\n' not in files:
            return None
        activity = args[3]
    else:
        root = Path(env['ANDROID_AVD_HOME']).resolve()
        if root.parent != Path('/private/tmp') or not private_dir(root) or '\nn' + str(root) + '/' not in files:
            return None
        if any(x.name in ('studio', 'studio64', 'Android Studio') for x in process_list().values()):
            return None
        # Preserve emulators when an adb client is currently running.
        for other, cmd in process_list().items():
            if cmd.name == 'adb':
                if 'fork-server' not in arguments(other)[0]:
                    return None
                connections = run('/usr/sbin/lsof', '-nP', '-p', str(other), '-Fn')
                if ':5037->' in connections:
                    return None
        activity = str(root.name)
    return [kind, int(started), thread, activity]


def reclaim_processes(old, apply, now):
    pending, sent = {}, []
    for pid, exe in process_list().items():
        if exe.name.lower() == 'godot':
            if not (DATA/'godot.enabled').is_file():
                continue
        elif exe != QEMU and not exe.name.lower().startswith('python'):
            continue
        try:
            ident = identify(pid, exe, now)
            if not ident:
                continue
            key = str(pid)
            last = old.get(key, {})
            if (not isinstance(last, dict) or last.get('identity') != ident
                    or not 0 < last.get('since', 0) <= last.get('seen', 0) <= now
                    or now - last['seen'] > 700):
                last = {'identity': ident, 'since': now}
            last['seen'] = now
            pending[key] = last
            if apply and now - last['since'] >= 290 and identify(pid, exe, time.time()) == ident:
                os.kill(pid, signal.SIGTERM)
                sent.append([pid, ident[0]])
                del pending[key]
        except (OSError, ValueError, IndexError, KeyError, TypeError, subprocess.SubprocessError):
            continue
    return pending, sent


def open_paths():
    result = subprocess.run(['/usr/sbin/lsof', '-nP', '-u', str(UID), '-Fn'],
                            capture_output=True, timeout=20, check=True)
    if result.stderr or not result.stdout:
        raise RuntimeError('incomplete file inventory')
    return {os.fsdecode(x[1:]) for x in result.stdout.splitlines() if x.startswith(b'n/')}


def busy(path, opened):
    return any(x == str(path) or x.startswith(str(path) + '/') for x in opened)


def old_file(path, limit):
    s = path.lstat()
    return (stat.S_ISREG(s.st_mode) and s.st_nlink == 1 and s.st_uid == UID
            and max(s.st_mtime, s.st_ctime, s.st_atime) < limit)


def downloads(apply, opened, now):
    base = HOME/'Library/Caches/electron'
    count = size = 0
    if base.exists() and private_dir(base):
        for folder in base.iterdir():
            if not re.fullmatch('[0-9a-f]{64}', folder.name) or not private_dir(folder):
                continue
            for item in folder.iterdir():
                if (not re.fullmatch(r'electron-v\d+\.\d+\.\d+-darwin-(arm64|x64)\.zip', item.name)
                        or busy(item, opened) or not old_file(item, now - 30*DAY)):
                    continue
                s = item.lstat()
                if apply:
                    if (busy(item, open_paths()) or not private_dir(folder)
                            or not old_file(item, now - 30*DAY) or item.lstat() != s):
                        continue
                    item.unlink()
                count += 1
                size += s.st_blocks * 512
    return dict(files=count, allocated=size)


def unchanged_tree(root, cutoff):
    # Skip newly modified dependencies as well as new top-level manifests.
    # Never follow links. A failed inspection blocks this batch.
    device = root.lstat().st_dev
    pending = [root]
    while pending:
        current = pending.pop()
        with os.scandir(current) as entries:
            for entry in entries:
                info = entry.stat(follow_symlinks=False)
                if (info.st_dev != device or info.st_uid != UID
                        or max(info.st_mtime, info.st_ctime) >= cutoff):
                    return False
                if stat.S_ISDIR(info.st_mode):
                    pending.append(entry.path)
    return True


def npx_keys(root, now, opened):
    if not root.exists() or not private_dir(root):
        return set()
    entries = list(root.iterdir())
    if any(len(p.name) > 16 and re.match('[0-9a-f]{16}', p.name) for p in entries):
        return set()
    keys = set()
    for folder in entries:
        if not re.fullmatch('[0-9a-f]{16}', folder.name) or not private_dir(folder):
            continue
        if busy(folder, opened):
            continue
        names = {p.name for p in folder.iterdir()}
        if names != {'node_modules', 'package-lock.json', 'package.json'}:
            continue
        modules = folder/'node_modules'
        if not private_dir(modules):
            continue
        if any(not old_file(folder/key, now-60*DAY) for key in ('package-lock.json', 'package.json')):
            continue
        if folder.stat().st_mtime < now-60*DAY and unchanged_tree(folder, now-60*DAY):
            keys.add(folder.name)
    return keys


def npx(apply, opened, now):
    root = HOME/'.npm/_npx'
    npm = HOME/'.local/bin/npm'
    if not npm.is_file():
        return 'missing'
    keys = npx_keys(root, now, opened)
    if not keys:
        return 0
    flags = [str(npm), '--offline', '--ignore-scripts', '--userconfig=/dev/null',
             '--globalconfig=/var/empty/aiusagebar-guard-npmrc', '--cache=' + str(root.parent), '--no-update-notifier']
    if not run(*flags, '--version').strip().startswith('11.'):
        return 'version'
    if apply:
        if any(x.name in ('npx', 'npm', 'npm exec') for x in process_list().values()):
            return 'busy'
        commands = run('/bin/ps', '-ww', '-U', str(UID), '-o', 'command=')
        keys = {k for k in keys & npx_keys(root, now, open_paths()) if str(root/k) not in commands}
        if keys:
            run(*flags, 'cache', 'npx', 'rm', *sorted(keys), timeout=180)
            return sum(not (root/k).exists() for k in keys)
    return len(keys)


def uv_idle(root, opened):
    if busy(root, opened):
        return False
    procs = process_list()
    if any(p.name in ('uv', 'uvx') or root in p.parents for p in procs.values()):
        return False
    for pid, exe in procs.items():
        shell = exe.name in ('bash', 'zsh', 'sh', 'fish', 'tcsh', 'nu')
        # macOS can hide the environment of system shells.
        if shell and run('/bin/ps', '-p', str(pid), '-o', 'tty=').strip() != '??':
            return False
        if shell or exe.name.lower().startswith('python'):
            if pid != os.getpid() and arguments(pid, check_uv=True):
                return False
    return str(root) not in run('/bin/ps', '-ww', '-U', str(UID), '-o', 'command=')


def uv_layout(root):
    buckets = {'wheels-v5', 'archive-v0', 'environments-v2', 'builds-v0', 'sdists-v9',
               'simple-v15', 'interpreter-v4', 'git-v0', 'flat-index-v2'}
    for entry in root.iterdir():
        if entry.name in {'.gitignore', 'CACHEDIR.TAG', '.git'} and not entry.is_symlink():
            continue
        if entry.name not in buckets or not private_dir(entry):
            return False
    # uv 0.6 canonicalizes each direct child before removing it.
    for name in ('archive-v0', 'environments-v2'):
        bucket = root/name
        for x in bucket.iterdir():
            if not private_dir(x):
                return False
            if name == 'archive-v0':
                if not re.fullmatch('[A-Za-z0-9_-]{16,21}', x.name):
                    return False
            elif re.fullmatch('[a-f0-9]{16}', x.name):
                for link in x.iterdir():
                    if (not link.is_symlink() or link.resolve().parent != root/'archive-v0'
                            or not re.fullmatch('[a-f0-9]{16}', link.name)):
                        return False
            elif not re.fullmatch(r'(comp|sheet|cut|pre-compact|session-start)-[a-f0-9]{12,16}', x.name):
                return False
            elif not (x/'pyvenv.cfg').is_file():
                return False
    return True


def prune_uv(apply, opened, now):
    root = HOME/'.cache/uv'
    if not root.exists() or not private_dir(root) or not Path(UV).is_file():
        return 'missing'
    if not uv_idle(root, opened):
        return 'busy'
    if not run(UV, '--version').startswith('uv 0.6.14 ') or not uv_layout(root):
        return 'unknown-layout'
    envs = root/'environments-v2'
    if not any(envs.iterdir()):
        return 'empty'
    recent = max([envs.stat().st_mtime] + [x.stat().st_mtime for x in envs.iterdir()])
    if recent > now - 12*3600:
        return 'recent'
    if not unchanged_tree(root, now - 12*3600):
        return 'recent'
    if not apply:
        return 'eligible'
    if not uv_layout(root) or not uv_idle(root, open_paths()):
        return 'changed'
    if max([envs.stat().st_mtime] + [x.stat().st_mtime for x in envs.iterdir()]) != recent:
        return 'changed'
    before = shutil.disk_usage(HOME).free
    run(UV, 'cache', 'prune', '--cache-dir', str(root), '--no-config', '--offline',
        '--no-python-downloads', timeout=1800)
    return {'free_delta': shutil.disk_usage(HOME).free - before}


def cycle(previous, apply, now):
    pending, sent = reclaim_processes(previous.get('pending', {}), apply, now)
    disk = shutil.disk_usage(HOME)
    state = {'time': now, 'pending': pending, 'term_sent': sent, 'free': disk.free,
             'history': previous.get('history', [])[-19:],
             'last': previous.get('last', {}).copy(), 'disk': previous.get('disk', {}).copy()}
    if sent:
        state['history'].append([now, sent])
    if disk.free < disk.total * .10:
        opened = None
        for name, action in [('electron', downloads), ('npx', npx), ('uv', prune_uv)]:
            if apply and now < state['last'].get(name, 0):
                continue
            try:
                if opened is None:
                    opened = open_paths()
                result = action(apply, opened, now)
            except (RuntimeError, OSError, subprocess.SubprocessError, ValueError) as error:
                result = 'error-' + type(error).__name__
            state['disk'][name] = result
            if apply:
                state['last'][name] = now + (1800 if isinstance(result, str) else DAY)
                if ((isinstance(result, dict) and result.get('files', 1))
                        or (isinstance(result, int) and result)):
                    state['history'].append([now, name, result])
    return state


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--apply', action='store_true')
    apply = parser.parse_args().apply
    if UID == 0:
        raise SystemExit('請使用一般帳號')
    if not apply:
        print(json.dumps(cycle({}, False, time.time()), indent=2))
        return
    os.umask(0o077)
    DATA.mkdir(parents=True, exist_ok=True)
    if not private_dir(DATA):
        raise SystemExit('資料夾權限異常')
    fd = os.open(DATA/'lock', os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, 'r+') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        path = DATA/'status.json'
        if path.is_symlink() or (path.exists() and (not path.is_file() or path.stat().st_size > 1024*1024
                                                   or path.stat().st_uid != UID)):
            raise SystemExit('狀態檔案異常')
        old = json.loads(path.read_text()) if path.is_file() else {}
        state = cycle(old, True, time.time())
        with tempfile.NamedTemporaryFile('w', dir=DATA, delete=False) as out:
            json.dump(state, out, indent=2)
        os.replace(out.name, path)


if __name__ == '__main__':
    main()
