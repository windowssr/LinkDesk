"""Hand a user-selected QR image to WeChat, using bounded, visible UI steps.

Never sends a chat message or clicks login, payment, permission, or auth buttons.
If the current WeChat UI is unfamiliar, leave the user in the mirrored window.
"""
from pathlib import Path
import re
import secrets
import shlex
import sys
import threading
import time
import xml.etree.ElementTree as ET

PACKAGE = 'com.tencent.mm'


def nodes(xml):
    start, end = xml.find('<?xml'), xml.rfind('</hierarchy>')
    if start < 0 or end < start or len(xml) > 2 * 1024 * 1024:
        return []
    root = ET.fromstring(xml[start:end + len('</hierarchy>')])
    return [dict(n.attrib) for n in root.iter('node') if n.get('package') == PACKAGE]


def center(node):
    match = re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', node.get('bounds', ''))
    if not match:
        return None
    x1, y1, x2, y2 = map(int, match.groups())
    if not (0 <= x1 < x2 <= 10000 and 0 <= y1 < y2 <= 10000):
        return None
    return ((x1 + x2) // 2, (y1 + y2) // 2)


def labeled(items, labels, contains=False):
    for n in items:
        if n.get('enabled', 'true') != 'true' or not center(n):
            continue
        values = (n.get('text', ''), n.get('content-desc', ''))
        if any((label in value if contains else label == value) for value in values for label in labels):
            return n
    return None


class Handoff:
    def __init__(self, adb, mirror, serial, job):
        self.adb, self.mirror, self.serial, self.job = adb, mirror, serial, job
        self.album = 'LinkDesk扫码-' + secrets.token_hex(4)
        self.directory = '/sdcard/Pictures/' + self.album
        self.remote = self.directory + '/LinkDesk-二维码.png'
        self.deadline = time.monotonic() + 40
        self.observed_activity = None
        self.last_step = 'wechat_open'

    def command(self, args, timeout=10):
        return self.adb(self.serial, args, timeout=timeout).decode('utf-8', 'replace')

    def stage(self, detail, progress):
        self.job.update(detail=detail, progress=progress)

    def activity(self):
        text = self.command(['shell', 'dumpsys', 'activity', 'activities'])
        for line in text.splitlines():
            if 'topResumedActivity' in line or 'mResumedActivity' in line:
                match = re.search(r'(com\.[\w.]+)/(\S+)', line)
                if match:
                    return match[1], match[2]
        return '', ''

    def ui(self):
        activity = self.activity()
        if activity[0] != PACKAGE or time.monotonic() >= self.deadline:
            return []
        try:
            found = nodes(self.command(['exec-out', 'uiautomator', 'dump', '--compressed', '/dev/tty'], timeout=7))
            if activity != self.activity():
                return []
            self.observed_activity = activity
            return found
        except (ValueError, ET.ParseError, RuntimeError):
            return []

    def tap(self, node, expected=None):
        package, activity = self.activity()
        if package != PACKAGE or (expected and expected not in activity) or self.observed_activity != (package, activity):
            return False
        fresh = self.ui()
        if node.get('_requires_album') and not labeled(fresh, [self.album]):
            return False
        signature = lambda n: tuple(n.get(key, '') for key in ('text', 'content-desc', 'bounds', 'resource-id', 'class'))
        if sum(signature(n) == signature(node) for n in fresh) != 1:
            return False
        point = center(node)
        if not point:
            return False
        self.command(['shell', 'input', 'tap', str(point[0]), str(point[1])])
        time.sleep(0.25)
        return True

    def fallback(self):
        print('[wechat] manual fallback at ' + self.last_step, file=sys.stderr, flush=True)
        return '截图已放入手机“' + self.album + '”相册。请在电脑投屏里的微信扫一扫中选取它；无需拿起手机。'

    def cleanup(self):
        try:
            self.command(['shell', 'rm', '-f', '--', shlex.quote(self.remote)], timeout=3)
            self.command(['shell', 'rmdir', '--', shlex.quote(self.directory)], timeout=3)
            self.command(['shell', 'am', 'broadcast', '-a', 'android.intent.action.MEDIA_SCANNER_SCAN_FILE', '-d', shlex.quote('file://' + self.remote)], timeout=3)
        except Exception:
            pass  # Only this transfer's unique image/folder is eligible for cleanup.

    def run(self, image):
        if 'package:' not in self.command(['shell', 'pm', 'path', PACKAGE]):
            raise ValueError('这台手机没有安装微信，请先在手机安装并登录微信。')
        self.stage('正在把框内截图发送到手机…', 0.1)
        self.command(['shell', 'mkdir', '-p', shlex.quote(self.directory)])
        self.command(['push', str(image), self.remote], timeout=30)
        # Index as an image, not merely a file in Download.
        self.command(['shell', 'am', 'broadcast', '-a', 'android.intent.action.MEDIA_SCANNER_SCAN_FILE', '-d', shlex.quote('file://' + self.remote)])
        timer = threading.Timer(600, self.cleanup)
        timer.daemon = True
        timer.start()
        self.stage('正在打开手机微信和投屏窗口…', 0.35)
        self.mirror({'device': self.serial})
        self.command(['shell', 'am', 'start', '-W', '-n', PACKAGE + '/.ui.LauncherUI',
                      '--ez', 'LauncherUI.From.Scaner.Shortcut', 'true'], timeout=15)
        items = []
        for _ in range(3):
            items = self.ui()
            if 'scann' in self.activity()[1].lower():
                break
            if 'LauncherUI' not in self.activity()[1]:
                return self.fallback()
            more = next((n for n in items if n.get('content-desc') in ('更多功能按钮', '更多功能', 'More options', 'More')), None)
            if not more or not self.tap(more, 'LauncherUI'):
                return self.fallback()
            scan = labeled(self.ui(), ['扫一扫', 'Scan'])
            if not scan or not self.tap(scan, 'LauncherUI'):
                return self.fallback()
        if 'scann' not in self.activity()[1].lower():
            return self.fallback()
        self.stage('正在选择微信相册中的临时二维码…', 0.55)
        self.last_step = 'scanner_album'
        items = self.ui()
        album = labeled(items, ['相册', '从相册选取二维码', '从相册选择二维码', 'Album', 'Photos'], contains=True)
        if not album or not self.tap(album, 'scann'):
            return self.fallback()
        items = self.ui()
        picker_activity = self.activity()[1]
        if not any(part in picker_activity.lower() for part in ['gallery', 'album', 'imagepicker']):
            return self.fallback()
        # Select the unique album first. Never assume the first recent photo is ours.
        self.last_step = 'album_folder'
        folder = labeled(items, [self.album])
        if not folder:
            dropdown = labeled(items, ['图片和视频', '所有图片', '所有照片', '最近项目', 'All photos', 'Photos and videos'])
            if not dropdown or not self.tap(dropdown):
                return self.fallback()
            items = self.ui()
            folder = labeled(items, [self.album])
        if not folder or not self.tap(folder):
            return self.fallback()
        items = self.ui()
        if not labeled(items, [self.album]):
            return self.fallback()
        self.last_step = 'own_image'
        candidates = []
        for n in items:
            desc = n.get('content-desc', '')
            if re.match(r'^(图片|照片|Photo|Image)\s*1(?:\D|$)', desc) and center(n):
                candidates.append(n)
        if len(candidates) != 1:
            return self.fallback()
        candidates[0]['_requires_album'] = True
        if not self.tap(candidates[0]):
            return self.fallback()
        self.stage('已选择截图，正在交给微信…', 0.85)
        # Some versions use a Done button after selecting an image. Sending is never clicked.
        items = self.ui()
        if any(part in self.activity()[1].lower() for part in ['gallery', 'album', 'imagepicker']):
            done = labeled(items, ['完成', 'Done'])
            if done:
                self.tap(done)
            else:
                return self.fallback()
        return '已把截图交给微信，请在电脑投屏中查看识别结果。登录、支付等确认由你操作。'
