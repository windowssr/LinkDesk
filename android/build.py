#!/usr/bin/python3
"""Build a small Java APK using the existing JDK, without Gradle or Android Studio."""
from pathlib import Path
import hashlib,json,os,secrets,subprocess,urllib.request,zipfile,shutil,xml.etree.ElementTree as ET

ROOT=Path(__file__).resolve().parents[1]
ANDROID=ROOT/'android'
TOOLS=ANDROID/'.tools'
BUILD=ANDROID/'build'
JAVA=Path('/opt/homebrew/opt/openjdk@17/bin')
DEPENDENCIES=[('org/java-websocket/Java-WebSocket/1.6.0/Java-WebSocket-1.6.0.jar','Java-WebSocket','1.6.0','MIT'),
              ('org/slf4j/slf4j-api/2.0.13/slf4j-api-2.0.13.jar','slf4j-api','2.0.13','MIT'),
              ('com/google/zxing/core/3.5.4/core-3.5.4.jar','ZXing','3.5.4','Apache-2.0')]

def run(args,**kwargs):subprocess.run([str(a) for a in args],check=True,**kwargs)
def main():
    run(['/usr/bin/python3',ANDROID/'setup-tools.py'])
    libs=TOOLS/'jars';libs.mkdir(exist_ok=True)
    lockfile=ANDROID/'dependencies.json'
    previous={x['file']:x for x in json.loads(lockfile.read_text())} if lockfile.exists() else {}
    records=[]
    for relative,name,version,license_name in DEPENDENCIES:
        url='https://repo.maven.apache.org/maven2/'+relative;p=libs/Path(relative).name
        if not p.exists():
            print('Downloading '+p.name,flush=True)
            with urllib.request.urlopen(url,timeout=30) as r:p.write_bytes(r.read())
        digest=hashlib.sha256(p.read_bytes()).hexdigest()
        if p.name in previous and previous[p.name]['sha256']!=digest:raise ValueError('Dependency checksum mismatch: '+p.name)
        records.append({'file':p.name,'name':name,'version':version,'license':license_name,'url':url,'sha256':digest})
    lockfile.write_text(json.dumps(records,indent=2)+'\n')
    BUILD.mkdir(exist_ok=True)
    classes=BUILD/'classes';generated=BUILD/'generated';dex=BUILD/'dex'
    for p in [classes,generated,dex]:
        if p.exists():shutil.rmtree(p)
        p.mkdir()
    run([TOOLS/'aapt2','compile','--dir',ANDROID/'res','-o',BUILD/'resources.zip'])
    run([TOOLS/'aapt2','link','-o',BUILD/'base.apk','--manifest',ANDROID/'AndroidManifest.xml','-I',TOOLS/'android.jar','--java',generated,'--min-sdk-version','30','--target-sdk-version','35',BUILD/'resources.zip'])
    jars=sorted(libs.glob('*.jar'))
    sources=sorted((ANDROID/'src').rglob('*.java'))+sorted(generated.rglob('*.java'))
    run([JAVA/'javac','-encoding','UTF-8','--release','8','-cp',os.pathsep.join(str(p) for p in [TOOLS/'android.jar']+jars),'-d',classes]+sources)
    run([JAVA/'jar','cf',BUILD/'classes.jar','-C',classes,'.'])
    run([JAVA/'java','-cp',TOOLS/'lib/d8.jar','com.android.tools.r8.D8','--min-api','30','--lib',TOOLS/'android.jar','--output',dex,BUILD/'classes.jar']+jars)
    apk=BUILD/'unsigned.apk';shutil.copyfile(BUILD/'base.apk',apk)
    with zipfile.ZipFile(apk,'a',compression=zipfile.ZIP_DEFLATED) as out:
        for p in dex.glob('*.dex'):out.write(p,p.name)
        out.writestr('assets/THIRD_PARTY.json',json.dumps(records,indent=2))
        out.writestr('assets/LICENSE-LinkDesk.txt',(ROOT/'LICENSE').read_text())
        manifest=ET.parse(ANDROID/'AndroidManifest.xml').getroot()
        namespace='{http://schemas.android.com/apk/res/android}'
        commit=subprocess.check_output(['git','rev-parse','HEAD'],cwd=ROOT,text=True).strip()
        dirty=bool(subprocess.check_output(['git','status','--porcelain'],cwd=ROOT))
        out.writestr('assets/BUILD-INFO.json',json.dumps({'version':manifest.attrib[namespace+'versionName'],'build':int(manifest.attrib[namespace+'versionCode']),'source_commit':commit,'dirty':dirty},indent=2)+'\n')
        out.writestr('assets/LICENSE-Apache-2.0.txt',(ROOT/'Resources/ThirdParty/scrcpy/LICENSE').read_text())
        for license_file in sorted((ANDROID/'licenses').glob('*.txt')):out.write(license_file,'assets/licenses/'+license_file.name)
        out.writestr('assets/NOTICE.txt','LinkDesk Companion uses Java-WebSocket 1.6.0 (MIT), SLF4J 2.0.13 (MIT) and ZXing 3.5.4 (Apache-2.0). See THIRD_PARTY.json for exact source coordinates.\n')
    run([TOOLS/'zipalign','-f','4',apk,BUILD/'aligned.apk'])
    private=ROOT/'.signing';private.mkdir(mode=0o700,exist_ok=True)
    password=private/'android-password';keystore=private/'android.keystore'
    if not password.exists():password.write_text(secrets.token_urlsafe(32));password.chmod(0o600)
    if not keystore.exists():
        env=dict(os.environ,LINKDESK_ANDROID_KEY_PASSWORD=password.read_text())
        run([JAVA/'keytool','-genkeypair','-keystore',keystore,'-storepass:env','LINKDESK_ANDROID_KEY_PASSWORD','-keypass:env','LINKDESK_ANDROID_KEY_PASSWORD','-alias','linkdesk','-keyalg','RSA','-keysize','3072','-validity','3650','-dname','CN=LinkDesk Companion,O=LinkDesk Project'],env=env)
        keystore.chmod(0o600)
    output=ROOT/'build/LinkDeskCompanion.apk';output.parent.mkdir(exist_ok=True)
    run([JAVA/'java','-jar',TOOLS/'lib/apksigner.jar','sign','--ks',keystore,'--ks-key-alias','linkdesk','--ks-pass','env:LINKDESK_ANDROID_KEY_PASSWORD','--key-pass','env:LINKDESK_ANDROID_KEY_PASSWORD','--out',output,BUILD/'aligned.apk'],env=dict(os.environ,LINKDESK_ANDROID_KEY_PASSWORD=password.read_text().strip()))
    run([JAVA/'java','-jar',TOOLS/'lib/apksigner.jar','verify','--verbose',output])
    print('Built:',output)
if __name__=='__main__':main()
