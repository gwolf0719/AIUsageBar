"""只在隔離目錄與測試子程序驗證。"""
import datetime as dt
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
import resource_guard as g
import install_guard as control


class TestGuard(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.now = time.time() + 7200
        self.thread = str(uuid.uuid4())
        self.rollout = self.home/'.codex/sessions/2026/12/29'/('rollout-test-'+self.thread+'.jsonl')
        self.rollout.parent.mkdir(parents=True)
        self.patch = patch.object(g, 'HOME', self.home)
        self.patch.start()
        self.addCleanup(self.patch.stop)

    def event(self, tag):
        with self.rollout.open('a') as f:
            f.write(json.dumps({'type': 'event_msg', 'timestamp': dt.datetime.now(dt.timezone.utc).isoformat(),
                                'payload': {'type': tag}}) + '\n')

    def test_controller_read_only_and_conflict(self):
        base = self.home/'guard'
        plist = self.home/'test.plist'
        with patch.multiple(control, base=base, script=base/'resource_guard.py', plist=plist), \
                patch.object(control, 'current', return_value=None), patch.object(control, 'ctl') as ctl:
            control.manage('status')
            self.assertFalse(control.summary()['enabled'])
            self.assertFalse(base.exists())
            plist.write_bytes(b'not our agent')
            with self.assertRaises(ValueError):
                control.manage('enable')
            self.assertEqual(plist.read_bytes(), b'not our agent')
            ctl.assert_not_called()

    def test_bad_record_does_not_block_pause(self):
        base = self.home/'guard'
        base.mkdir()
        (base/'status.json').write_text('bad json')
        plist = self.home/'agent.plist'
        plist.write_bytes(control.config)
        with patch.multiple(control, base=base, script=base/'resource_guard.py', plist=plist), \
                patch.object(control, 'current', return_value='state = not running'), patch.object(control, 'ctl') as ctl:
            self.assertTrue(control.summary()['failed'])
            control.manage('disable')
            ctl.assert_called_with('bootout', control.service)

    def test_unrecognized_launch_error(self):
        with patch.object(control, 'ctl', return_value=subprocess.CompletedProcess([], 1, '', 'denied')):
            with self.assertRaises(ValueError):
                control.current()

    def test_bootstrap_rollback(self):
        base = self.home/'guard'
        plist = self.home/'agent.plist'
        def invoke(cmd, *args, **kwargs):
            if cmd == 'bootstrap':
                raise subprocess.CalledProcessError(1,cmd)
        with patch.multiple(control, base=base, script=base/'resource_guard.py', plist=plist), \
                patch.object(control, 'current', return_value=None), patch.object(control, 'ctl',side_effect=invoke):
            with self.assertRaises(subprocess.CalledProcessError):
                control.manage('enable')
            self.assertFalse(plist.exists())
            self.assertFalse((base/'resource_guard.py').exists())

    def test_recent_nested_file(self):
        root = self.home/'deep'
        folder = root/'nested'
        folder.mkdir(parents=True)
        path = folder/'new'
        path.write_text('new')
        self.assertFalse(g.unchanged_tree(root,time.time()-100))
        self.assertTrue(g.unchanged_tree(root,time.time()+10))

    def test_controller_install_pause(self):
        base = self.home/'guard'
        plist = self.home/'test.plist'
        with patch.multiple(control, base=base, script=base/'resource_guard.py', plist=plist), \
                patch.object(control, 'current', return_value=None) as job, patch.object(control, 'ctl') as ctl:
            control.manage('enable')
            self.assertEqual((base/'resource_guard.py').read_bytes(), control.source.read_bytes())
            self.assertEqual(plist.read_bytes(), control.config)
            ctl.assert_called_with('bootstrap', control.domain, str(plist))
            job.return_value = 'state = running'
            with self.assertRaises(ValueError):
                control.manage('disable')
            job.return_value = 'state = not running'
            control.manage('disable')
            ctl.assert_called_with('bootout', control.service)
            self.assertTrue(plist.exists())

    def test_real_preview_exit_and_active_protection(self):
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            port = sock.getsockname()[1]
        (self.home/'app/src/main/assets/game').mkdir(parents=True)
        child = subprocess.Popen([sys.executable, '-m', 'http.server', str(port), '--bind',
                                  '127.0.0.1', '--directory', 'app/src/main/assets/game'],
                                 env={'CODEX_THREAD_ID': self.thread, 'AIUSAGEBAR_QA':'exclusive', 'PATH': '/bin:/usr/bin'},
                                 cwd=self.home, stderr=subprocess.DEVNULL)
        try:
            for _ in range(80):
                try:
                    with socket.create_connection(('127.0.0.1', port), .1):
                        break
                except OSError:
                    time.sleep(.05)
            time.sleep(.1)
            exe = g.process_list()[child.pid]
            with patch.object(g, 'process_list', return_value={child.pid:exe}):
                self.event('task_started')
                self.assertEqual(g.reclaim_processes({}, True, self.now), ({}, []))
                self.event('task_complete')
                self.assertEqual(g.reclaim_processes({}, True, time.time()), ({}, []))
                pending, sent = g.reclaim_processes({}, True, self.now)
                self.assertIn(str(child.pid), pending)
                self.assertFalse(sent)
                self.event('task_started')
                self.assertEqual(g.reclaim_processes(pending, True, self.now+300), ({}, []))
                self.event('task_complete')
                with patch.object(g.time, 'time', return_value=self.now+300):
                    _, sent = g.reclaim_processes(pending, True, self.now+300)
                    self.assertEqual(sent, [[child.pid, 'game-preview']])
                self.assertEqual(child.wait(3), -15)
        finally:
            if child.poll() is None:
                child.terminate()
                child.wait(3)

    def test_godot_arguments(self):
        args = ['godot', '--headless', '--fixed-fps', '60', '--main-pack', 'release/test.pck',
                '--log-file', '/project/tests/result/test.log', '--script', '/project/tests/idle.gd']
        self.assertEqual('godot-qa', g.target(Path('godot'), args, {}))
        self.assertIsNone(g.target(g.GODOT, args, {'AIUSAGEBAR_KEEP': '1'}))
        for variant in (args[:1]+args[2:], args+['--editor'], args+['--export-release', 'Linux'],
                        args+['--windowed'], args+['--remote-debug', 'tcp://localhost'],
                        args+['--', '--headless'], args+['--path','a'], args+['--script','b.gd'],
                        args[:-1]+['/project/game/main.gd'], args[:7]+['/another/result.log']+args[8:],
                        args[:-2], args[:-1]+['res://tests/task.gd']):
            self.assertIsNone(g.target(g.GODOT, variant, {}), variant)

    def test_godot_opt_in_and_history(self):
        base = self.home/'guard'
        base.mkdir(mode=0o700)
        plist = self.home/'job.plist'
        plist.write_bytes(control.config)
        script = base/'resource_guard.py'
        script.write_bytes(control.source.read_bytes())
        with patch.multiple(control, base=base, script=script, plist=plist), \
                patch.object(control, 'current', return_value='state = not running'):
            self.assertFalse(control.summary()['godot'])
            control.manage('godot-on')
            self.assertTrue(control.godot_enabled())
            with (base/'lock').open('r+') as lock:
                g.fcntl.flock(lock, g.fcntl.LOCK_EX)
                with self.assertRaises(BlockingIOError):
                    control.manage('godot-off')
            self.assertTrue(control.godot_enabled())
            (base/'status.json').write_text(json.dumps(dict(history=[[10,[[1,'godot-qa'],[2,'game-preview']]]],
                time=10,last={},pending={'9':{'identity':['godot-qa']}},disk={})))
            info = control.summary()
            self.assertEqual(info['history'], [[10,'godot',1],[10,'term',1]])
            self.assertEqual(info['godotPending'], 1)
            control.manage('godot-off')
            self.assertFalse(control.godot_enabled())
            flag = base/'godot.enabled'
            flag.symlink_to(script)
            self.assertFalse(control.summary()['godot'])
            self.assertTrue(control.summary()['failed'])
            flag.unlink()
            script.write_bytes(b'old')
            with self.assertRaises(ValueError):
                control.manage('godot-on')

    @unittest.skipUnless(g.GODOT.is_file(), 'Godot is not installed')
    def test_godot_real_orphan(self):
        # A bounded sleeper with a disposable user directory. Simulate time only.
        root = self.home
        tests = root/'tests'
        tests.mkdir()
        script, log = tests/'idle.gd', tests/'idle.log'
        (root/'project.godot').write_text('config_version=5\n[application]\nconfig/name="AIUsageBar QA"\n')
        script.write_text('extends SceneTree\nfunc _initialize():\n    print("ready")\n    OS.delay_msec(25000)\n    quit()\n')
        env = dict(HOME=str(root), CFFIXED_USER_HOME=str(root), PATH='/usr/bin:/bin', CODEX_THREAD_ID=self.thread)
        args = [str(g.GODOT), '--headless', '--fixed-fps', '60', '--path', str(root),
                '--log-file', str(log), '--script', str(script)]
        # The launcher exits, so the OS reparents only this test process to PID 1.
        launch = ('import subprocess,sys; d=subprocess.DEVNULL; '
                  'print(subprocess.Popen(sys.argv[1:],stdin=d,stdout=d,stderr=d,start_new_session=True).pid)')
        pid = int(subprocess.check_output([sys.executable, '-I', '-c', launch]+args, env=env, cwd=root))
        try:
            for _ in range(80):
                if log.exists() and 'ready' in log.read_text():
                    break
                time.sleep(.05)
            self.assertTrue(log.exists())
            exe = g.process_list()[pid]
            with patch.object(g, 'DATA', root), patch.object(g, 'process_list', return_value={pid:exe}):
                self.event('task_complete')
                self.assertEqual(g.reclaim_processes({}, True, self.now), ({}, []))
                marker = root/'godot.enabled'
                control.write_file(marker, b'on\n')
                self.event('task_started')
                self.assertEqual(g.reclaim_processes({}, True, self.now), ({}, []))
                self.event('task_complete')
                self.assertIsNone(g.identify(pid, exe, time.time()))
                first, sent = g.reclaim_processes({}, True, self.now)
                self.assertIn(str(pid), first)
                self.assertEqual(sent, [])
                with log.open('rb'):
                    self.assertIsNone(g.identify(pid, exe, self.now+300))
                with patch.object(g, 'run', return_value='n' + str(log) + '\ntFIFO\n') as listing:
                    self.assertIsNone(g.godot_activity(pid, args, self.now+300))
                    listing.assert_called_once_with('/usr/sbin/lsof', '-nP', '-a', '-p', str(pid), '-Fftn')
                marker.unlink()
                self.assertEqual(g.reclaim_processes(first, True, self.now+300), ({}, []))
                control.write_file(marker, b'on\n')
                first, _ = g.reclaim_processes({}, True, self.now)
                log.write_text('progress')
                changed, sent = g.reclaim_processes(first, True, self.now+300)
                self.assertEqual(sent, [])
                self.assertEqual(changed[str(pid)]['since'], self.now+300)
                self.event('task_started')
                self.assertEqual(g.reclaim_processes(changed, True, self.now+600), ({}, []))
                self.event('task_complete')
                pending, _ = g.reclaim_processes({}, True, self.now+900)
                run = g.run
                def resume_during_check(*cmd):
                    output = run(*cmd)
                    if '-t' in cmd and cmd[0] == '/usr/sbin/lsof':
                        self.event('task_started')
                    return output
                with patch.object(g, 'run', side_effect=resume_during_check):
                    self.assertIsNone(g.identify(pid, exe, self.now+1200))
                self.event('task_complete')
                with patch.object(g.time, 'time', return_value=self.now+1200):
                    _, sent = g.reclaim_processes(pending, True, self.now+1200)
                self.assertEqual(sent, [[pid,'godot-qa']])
            for _ in range(50):
                if pid not in g.process_list():
                    break
                time.sleep(.05)
            self.assertNotIn(pid, g.process_list())
        finally:
            try:
                if g.arguments(pid)[0] == args:
                    os.kill(pid, g.signal.SIGTERM)
            except (OSError, ProcessLookupError):
                pass

    def test_android(self):
        args = ['emulator', '-avd', 'AcornTabletQA', '-port', '5586', '-no-window', '-no-snapshot']
        env = {'AIUSAGEBAR_QA':'exclusive','ANDROID_AVD_HOME':'/tmp/acorn-tablet-qa.abc123'}
        self.assertEqual(g.target(g.QEMU, args, env), 'android-qa')
        self.assertIsNone(g.target(g.QEMU, args, {'ANDROID_AVD_HOME':env['ANDROID_AVD_HOME']}))
        self.assertIsNone(g.target(g.QEMU, args, {'ANDROID_AVD_HOME':'/Users/test/.android/avd'}))
        self.assertIsNone(g.target(g.QEMU, args, dict(env,AIUSAGEBAR_KEEP='1')))
        self.assertIsNone(g.target(g.QEMU, args[:-1], env))
        self.assertIsNone(g.target(g.QEMU, args[:2]+['Pixel_9']+args[3:], env))

    def test_android_standin(self):
        with tempfile.TemporaryDirectory(dir='/private/tmp', prefix='acorn-tablet-qa.') as d:
            marker = Path(d)/'emulator-restart.log'
            env = {'ANDROID_AVD_HOME': d, 'AIUSAGEBAR_QA':'exclusive', 'CODEX_THREAD_ID':self.thread}
            args = [sys.executable, '-c', 'import time; time.sleep(30)', '-avd', 'AcornTabletQA',
                    '-port', '5586', '-no-window', '-no-snapshot', '-memory', '4096']
            with marker.open('w') as handle:
                child = subprocess.Popen(args, stdout=handle, env=env)
            try:
                time.sleep(.15)
                self.event('task_complete')
                pid = child.pid
                exe = g.process_list()[pid]
                with patch.object(g, 'QEMU', exe), patch.object(g, 'process_list', return_value={pid:exe}):
                    pending, _ = g.reclaim_processes({}, True, self.now)
                    self.assertEqual(pending[str(pid)]['identity'][0], 'android-qa')
                    with patch.object(g, 'process_list',return_value={pid:exe, os.getpid():Path('/test/adb')}):
                        self.assertIsNone(g.identify(pid, exe, self.now+300))
                    with patch.object(g.time, 'time', return_value=self.now+300):
                        _, sent = g.reclaim_processes(pending, True, self.now+300)
                        self.assertEqual(sent, [[pid, 'android-qa']])
                    self.assertEqual(child.wait(3), -15)
            finally:
                if child.poll() is None:
                    child.terminate()
                    child.wait(3)

    def test_missing_or_active(self):
        self.assertFalse(g.closed_task(self.thread, 1, self.now))
        self.event('task_complete')
        self.event('user_message')
        self.assertFalse(g.closed_task(self.thread, 1, self.now))
        self.assertFalse(g.closed_task('../bad', 1, self.now))

    def test_reused_pid(self):
        with patch.object(g, 'process_list', return_value={123:g.QEMU}), \
                patch.object(g, 'identify', side_effect=[['x'],['x'],['y']]), \
                patch.object(g.os, 'kill') as kill:
            old, _ = g.reclaim_processes({}, True, self.now)
            g.reclaim_processes(old, True, self.now+300)
            kill.assert_not_called()

    def test_downloads(self):
        folder = self.home/'Library/Caches/electron'/('a'*64)
        folder.mkdir(parents=True)
        item = folder/'electron-v42.0.1-darwin-arm64.zip'
        item.write_bytes(b'cache')
        other = folder/'work.zip'
        other.write_bytes(b'keep')
        link = folder/'electron-v42.0.2-darwin-arm64.zip'
        link.symlink_to(other)
        later = self.now+31*g.DAY
        self.assertEqual(g.downloads(False,set(),later)['files'],1)
        self.assertEqual(g.downloads(True,set(),self.now)['files'],0)
        self.assertEqual(g.downloads(True,{str(item)},later)['files'],0)
        self.assertEqual(g.downloads(True,set(),later)['files'],1)
        self.assertTrue(link.exists() and other.exists())

    def test_npx_only_known(self):
        base = self.home/'.npm/_npx'
        key = 'f'*16
        folder = base/key
        (folder/'node_modules').mkdir(parents=True)
        for file in ['package.json','package-lock.json']:
            (folder/file).write_text('{}')
        (base/'.DS_Store').touch()
        later = self.now+61*g.DAY
        self.assertEqual(g.npx_keys(base, later, set()), {key})
        self.assertEqual(g.npx_keys(base, later, {str(folder/'node_modules/index.js')}), set())
        (folder/'notes').write_text('preserve')
        self.assertEqual(g.npx_keys(base, later, set()), set())
        (folder/'notes').unlink()
        (self.home/'.local/bin').mkdir(parents=True)
        (self.home/'.local/bin/npm').symlink_to(Path.home()/'.local/bin/npm')
        with patch.dict(g.ENV, {'HOME': str(self.home)}):
            self.assertEqual(g.npx(True, set(), later), 1)
        self.assertFalse(folder.exists())

    def test_uv_shell_reference(self):
        root = self.home/'.cache/uv'
        (root/'env/bin').mkdir(parents=True)
        alias = self.home/'alias'
        alias.symlink_to(root/'env')
        child = subprocess.Popen([sys.executable, '-c', 'import time;time.sleep(20)'], env={'VIRTUAL_ENV':str(alias)})
        try:
            self.assertTrue(g.arguments(child.pid,check_uv=True))
        finally:
            child.terminate()
            child.wait(3)

    def test_pause_resets_pending(self):
        with patch.object(g, 'process_list', return_value={124:g.QEMU}), \
                patch.object(g, 'identify', return_value=['qa']), patch.object(g.os, 'kill') as kill:
            old, _ = g.reclaim_processes({}, True, self.now)
            g.reclaim_processes(old, True, self.now+3600)
            kill.assert_not_called()

    def test_uv_prune_fixture(self):
        root = self.home/'.cache/uv'
        env = root/'archive-v0'/('X'*21)
        bucket = root/'environments-v2'/('a'*16)
        env.mkdir(parents=True)
        (env/'pyvenv.cfg').write_text('uv = 0.6.14\n')
        bucket.mkdir(parents=True)
        (bucket/('e'*16)).symlink_to(env)
        outside = self.home/'project/.venv'
        outside.mkdir(parents=True)
        bad = root/'archive-v0'/('y'*21)
        bad.symlink_to(outside)
        self.assertFalse(g.uv_layout(root))
        bad.unlink()
        self.assertTrue(g.uv_layout(root))
        self.assertEqual(g.prune_uv(True, {str(env/'bin/python')}, self.now), 'busy')
        with patch.object(g, 'process_list', return_value={}), patch.dict(g.ENV, {'HOME':str(self.home)}):
            self.assertEqual(g.prune_uv(True, set(), self.now), 'recent')
            self.assertEqual(g.prune_uv(False, set(), self.now+g.DAY), 'eligible')
            self.assertTrue(env.exists())
            with patch.object(g, 'open_paths', return_value={str(env/'lib/using')}):
                self.assertEqual(g.prune_uv(True, set(), self.now+g.DAY), 'changed')
            result = g.prune_uv(True, set(), self.now+g.DAY)
            self.assertIn('free_delta', result)
        self.assertFalse(env.exists())
        self.assertTrue(outside.exists())


if __name__ == '__main__':
    unittest.main()
