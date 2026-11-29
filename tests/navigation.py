#!/usr/bin/python3
"""USB/Wi-Fi navigation routes only the three supported Android key events."""
import importlib.util
import json
from pathlib import Path
import tempfile

spec=importlib.util.spec_from_file_location('linkdesk_navigation',Path(__file__).resolve().parents[1]/'backend/service.py')
m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
with tempfile.TemporaryDirectory(prefix='linkdesk-navigation-') as temp:
    root=Path(temp)
    executable=root/'adb'
    executable.write_text('''#!/usr/bin/python3
import json,sys,pathlib
with (pathlib.Path(__file__).parent/'calls.jsonl').open('a') as f:f.write(json.dumps(sys.argv[1:])+'\\n')
''')
    executable.chmod(0o755)
    m.TOOLS=root
    m.USB=[{'id':'usb-phone','status':'device'}]
    m.WIRELESS=[{'id':'wifi-phone','status':'device','adbPort':49123}]
    for serial in ['usb-phone','wifi-phone']:
        for action in ['back','home','recent']:
            reply=m.navigate_phone({'device':serial,'action':action})
            assert reply['ok'] and reply['action']==action
    calls=[json.loads(l) for l in (root/'calls.jsonl').read_text().splitlines()]
    for index,key in enumerate(['4','3','187']):
        assert calls[index]==['-s','usb-phone','shell','input','keyevent',key]
        assert calls[index+3]==['-P','49123','-s','wifi-phone','shell','input','keyevent',key]
    for action in ['power','confirm','4; reboot','shell','',None]:
        try:m.navigate_phone({'device':'usb-phone','action':action})
        except ValueError:pass
        else:raise AssertionError('unsupported action accepted')
    for serial in ['disconnected','usb-phone; reboot','']:
        try:m.navigate_phone({'device':serial,'action':'home'})
        except ValueError:pass
        else:raise AssertionError('unknown phone accepted')
    m.USB[0]['status']='offline'
    try:m.navigate_phone({'device':'usb-phone','action':'back'})
    except ValueError:pass
    else:raise AssertionError('offline phone accepted')
    assert len((root/'calls.jsonl').read_text().splitlines())==6
    print('PASS: back/home/recent map to 4/3/187; USB and isolated Wi-Fi server route correctly')
    print('PASS: unsupported operations, disconnected devices and offline phones send no commands')
