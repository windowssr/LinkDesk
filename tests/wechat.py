#!/usr/bin/python3
"""Guarded WeChat navigation: own album only, ambiguous UI falls back to user."""
import importlib.util
from pathlib import Path
import tempfile

spec=importlib.util.spec_from_file_location('wechat_handoff',Path(__file__).resolve().parents[1]/'backend/wechat.py')
w=importlib.util.module_from_spec(spec);spec.loader.exec_module(w)
def node(text='',desc='',bounds='[10,20][110,120]',package='com.tencent.mm'):
    return {'text':text,'content-desc':desc,'bounds':bounds,'package':package,'enabled':'true'}
xml='<?xml version="1.0"?><hierarchy><node package="com.tencent.mm" text="相册" bounds="[0,0][100,100]"/><node package="other.app" text="相册" bounds="[0,0][100,100]"/></hierarchy>'
assert len(w.nodes(xml))==1
assert w.center(node())==(60,70)
assert w.center(node(bounds='[0,0][-1,100]')) is None
assert w.labeled([node(text='确认登录'),node(text='支付')],['相册']) is None
print('PASS: UI parser limits package; invalid bounds rejected; auth/payment labels do not match navigation')
sent=[]
guarded=w.Handoff(lambda *a,**k: sent.append(a) or b'',lambda d:None,'fixture-device',{})
guarded.observed_activity=(w.PACKAGE,'.plugin.gallery.ui.AlbumPreviewUI')
guarded.activity=lambda:('other.app','.AnotherActivity')
assert not guarded.tap(node(desc='图片1')) and not sent
guarded.activity=lambda:(w.PACKAGE,'.plugin.gallery.ui.AlbumPreviewUI')
guarded.ui=lambda:[node(text='其他相册'),node(desc='图片1')]
photo=node(desc='图片1');photo['_requires_album']=True
assert not guarded.tap(photo) and not sent
guarded.ui=lambda:[node(desc='相册'),node(desc='相册')]
assert not guarded.tap(node(desc='相册')) and not sent
print('PASS: changed app, lost transfer album and ambiguous current controls produce no input events')
class Simulated(w.Handoff):
    def __init__(self,ambiguous=False):
        self.state='scanner';self.actions=[];self.ambiguous=ambiguous
        super().__init__(lambda *a,**k:b'',lambda d:self.actions.append('mirror'),'fixture-device',{})
    def activity(self):
        names={'scanner':'.plugin.scanner.ui.BaseScanUI','gallery':'.plugin.gallery.ui.AlbumPreviewUI','folders':'.plugin.gallery.ui.AlbumPreviewUI','own':'.plugin.gallery.ui.AlbumPreviewUI','result':'.plugin.scanner.ui.BaseScanUI'}
        return w.PACKAGE,names[self.state]
    def command(self,args,timeout=10):
        self.actions.append(args)
        if args[:3]==['shell','pm','path']:return 'package:/data/app/wechat.apk'
        return ''
    def ui(self):
        if self.state=='scanner':return [node(desc='相册')]
        if self.state=='gallery':return [node(text='图片和视频')]
        if self.state=='folders':return [node(text=self.album)]
        if self.state=='own':return [node(text=self.album),node(desc='图片1')]+([node(desc='图片1')] if self.ambiguous else [])
        return []
    def tap(self,n,expected=None):
        self.actions.append(n.get('text') or n.get('content-desc'))
        self.state={'scanner':'gallery','gallery':'folders','folders':'own','own':'result'}[self.state]
        return True
with tempfile.TemporaryDirectory() as temp:
    image=Path(temp)/'test.png';image.write_bytes(b'fixture')
    good=Simulated();result=good.run(image)
    assert '已把截图交给微信' in result and good.state=='result'
    assert good.album in good.actions and '图片1' in good.actions
    assert not any(a in good.actions for a in ['发送','登录','支付','确认','允许'])
    uncertain=Simulated(True);result=uncertain.run(image)
    assert '请在电脑投屏' in result and '图片1' not in uncertain.actions
print('PASS: only the unique transfer album is selected; ambiguous thumbnails fall back without clicking')
