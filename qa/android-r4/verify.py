"""QA-only receipts for exact Linux host Android release *build*, not a phone run."""
import argparse,hashlib,io,json,os,plistlib,re,struct,subprocess,tarfile,zipfile
from pathlib import Path
HERE=Path(__file__).resolve().parent
M=json.loads((HERE/'manifest.json').read_text())

def require(v,msg):
    if not v:raise RuntimeError(msg)

def sha(path):
    with path.open('rb') as f:return hashlib.file_digest(f,'sha256').hexdigest()
def spec(path):
    b=path.read_bytes();return {'bytes':len(b),'sha256':hashlib.sha256(b).hexdigest(),'blob':hashlib.sha1(f'blob {len(b)}\0'.encode()+b).hexdigest()}
def dump(path,obj):path.write_text(json.dumps(obj,indent=2)+'\n')
def git(root,*args):return subprocess.check_output(['git','-C',str(root),*args],text=True).strip()

def source(root,phase):
    require(git(root,'rev-parse','HEAD')==M['app_pin'],'wrong app revision')
    loom=root/'packages/Loom'
    require(git(root,'rev-parse','HEAD:packages/Loom')==M['app_loom_gitlink'],'wrong stock app Loom gitlink')
    require(git(loom,'rev-parse','HEAD')==M['selected_loom'],'wrong selected accepted official Loom revision')
    git(loom,'merge-base','--is-ancestor',M['app_loom_gitlink'],M['selected_loom'])
    require(int(git(loom,'rev-list','--count',M['app_loom_gitlink']+'..'+M['selected_loom']))==M['loom_advance_commits'],'wrong selected Loom ancestry')
    for rel,want in M['stock_app'].items():
        require(spec(root/rel)==want,'unexpected unmodified app source '+rel)
    for rel,entry in M['app'].items():
        require(spec(root/rel)==entry[phase],'wrong exact app source '+rel)
    for rel,want in M['loom'].items():
        require(spec(loom/rel)==want,'wrong exact Loom source '+rel)
    changed=set(M['app']) if phase=='post' else set()
    require(set(git(root,'diff','--cached','--name-only','--ignore-submodules=all').splitlines())==changed,'unexpected staged app source')
    require(not git(root,'diff','--name-only','--ignore-submodules=all'),'unexpected unstaged app source')
    require(not git(root,'ls-files','--others','--exclude-standard'),'unexpected untracked app source')
    require(not git(loom,'status','--porcelain','--ignore-submodules=all'),'unexpected Loom edits')
    git(root,'diff','--cached','--check')
def target(package,name):
    rows=[t for t in package['targets'] if t['name']==name];require(len(rows)==1,'wrong manifest target '+name);return rows[0]
def dep_name(dep):
    require(type(dep) is dict and len(dep)==1,'bad dependency schema')
    value=next(iter(dep.values()));require(type(value) is list and value and type(value[0]) is str,'bad dependency payload');return value[0]
def dep(package,targetname,want):return [d for d in target(package,targetname)['dependencies'] if dep_name(d)==want]
def platform_conditions(entry):
    # PackageDescription encoded dependency condition is a dictionary in
    # the dependency case array; reject any non-Linux platform or trait.
    value=next(iter(entry.values()));matches=[v for v in value if isinstance(v,dict) and 'platformNames' in v]
    require(len(matches)==1,'missing precisely one target platform condition')
    return matches[0]['platformNames']
def flat_strings(node):
    if isinstance(node,str):return {node}
    if isinstance(node,list):return set().union(*(flat_strings(x) for x in node)) if node else set()
    if isinstance(node,dict):return set().union(*(flat_strings(x) for x in node.values())) if node else set()
    return set()
def graph(out):
    def load(phase,mode,repo):return json.loads((out/f'{phase}-{mode}-{repo}.json').read_text())
    a0=load('stock','android','app');a1=load('candidate','android','app')
    for name in ('PlatformLinux','LinuxServices'):
        require(dep(a0,'TelegramStart',name) and not dep(a1,'TelegramStart',name),'Android host graph did not remove Linux-only target '+name)
    has_linux=lambda p:any(Path(v).name.casefold()=='linuxservices' for v in flat_strings(p['dependencies']))
    require(has_linux(a0) and not has_linux(a1),'Android manifest still imports LinuxServices')
    require({t['name'] for t in a1['targets']}=={'TelegramStart','CAndroidProcess','TelegramAndroid'},'wrong Android targets')
    require(len(a1['products'])==1 and a1['products'][0]['name']=='Telegram' and a1['products'][0]['targets']==['TelegramAndroid'],'wrong Android native product')
    require(load('stock','linux','app')==load('candidate','linux','app'),'normal Linux app graph changed')
    for mode in ('android','linux'):
        loom=load('stock',mode,'loom')
        edge=dep(loom,'LoomDesktop','LinuxPortal')
        require(len(edge)==1 and platform_conditions(edge[0])==['linux'],'upstream Loom LinuxPortal not Linux-conditioned')
    dump(out/'manifest-graph-receipt.json',{'normal_linux_graph_unchanged':True,'android_linux_only_edges_removed':True,'upstream_loom_linuxportal_condition':True})
def inspect_apk(apk,scratch,products,out):
    require(apk.is_file() and products.is_dir() and products.name=='Release-android-aarch64' and products.resolve().is_relative_to((scratch/'swift').resolve()),'missing actual native Release Android product directory inside isolated scratch')
    native=products/'libTelegram.so';require(native.is_file(),'missing actual Swift-built Android libTelegram.so')
    def android_elf(raw):return len(raw)>=20 and raw[:6]==b'\x7fELF\x02\x01' and int.from_bytes(raw[18:20],'little')==183 and int.from_bytes(raw[16:18],'little')==3
    with native.open('rb') as f:require(android_elf(f.read(20)),'native Swift product is not AArch64 ELF shared library')
    with zipfile.ZipFile(apk) as z:
        require(z.testzip() is None,'invalid actual APK zip CRC')
        names=z.namelist();require(len(names)==len(set(names)),'duplicate actual APK entries')
        require(z.read('classes.dex')[:4]==b'dex\n','not actual DEX')
        libs={n for n in names if n.startswith('lib/') and n.endswith('.so')}
        require(all(n.startswith('lib/arm64-v8a/') for n in libs),'foreign ABI packaged')
        require({'lib/arm64-v8a/libTelegram.so','lib/arm64-v8a/libloomhost.so','lib/arm64-v8a/libswiftCore.so','lib/arm64-v8a/libc++_shared.so'}<=libs,'missing required native app/runtime libraries')
        directory=scratch/'apk/lib/arm64-v8a';require({p.name for p in directory.glob('*.so')}=={Path(n).name for n in libs},'package native library inventory differs from actual build output')
        receipts={}
        for n in sorted(libs):
            with z.open(n) as f:
                h=hashlib.sha256();head=f.read(20);require(android_elf(head),'wrong ELF ABI '+n);h.update(head)
                for one in iter(lambda:f.read(1024*1024),b''):h.update(one)
            digest=h.hexdigest();actual=directory/Path(n).name
            require(digest==sha(actual),'APK library differs from actual stripped output '+n);receipts[n]=digest
        # Stream exact asset archive into a local QA file, no extraction of its paths.
        tar_path=out/'checked-app.tar'
        try:
            with z.open('assets/app.tar') as f,tar_path.open('wb') as dest:
                h=hashlib.sha256()
                for one in iter(lambda:f.read(1024*1024),b''):h.update(one);dest.write(one)
            assetsha=h.hexdigest();require(z.read('assets/app.sha256').decode().strip()==assetsha,'APK asset tar checksum mismatch')
            with tarfile.open(tar_path) as t:
                entries=t.getnames();require(all(not n.startswith('/') and '..' not in Path(n).parts for n in entries),'unsafe packaged tar member')
                info=plistlib.loads(t.extractfile('Info.plist').read());require(info['CFBundleIdentifier']=='org.telegram.loom.preview' and info['SOURCE']=='STABLE','not actual release app metadata')
                require('TELEGRAM_API_ID' not in info and 'TELEGRAM_API_HASH' not in info,'API credentials present in QA APK')
                require(any(n.endswith('.resources') or '.resources/' in n or n.endswith('.bundle') or '.bundle/' in n for n in entries),'real app resource bundles absent')
        finally:tar_path.unlink(missing_ok=True)
        sizes={'mdpi':48,'hdpi':72,'xhdpi':96,'xxhdpi':144,'xxxhdpi':192};icons={}
        for density,want in sizes.items():
            matches=[n for n in names if re.fullmatch(r'res/mipmap-'+density+r'(?:-v\d+)?/icon\.png',n)]
            require(len(matches)==1,'wrong packaged icon density '+density)
            raw=z.read(matches[0]);require(raw[:8]==b'\x89PNG\r\n\x1a\n' and raw[12:16]==b'IHDR' and struct.unpack('>II',raw[16:24])==(want,want),'bad actual APK icon dimensions '+density)
            icons[density]={'path':matches[0],'size':[want,want],'sha256':hashlib.sha256(raw).hexdigest()}
    dump(out/'release-build-receipt.json',{'app_pin':M['app_pin'],'app_loom_gitlink':M['app_loom_gitlink'],'selected_loom':M['selected_loom'],'loom_advance_commits':M['loom_advance_commits'],'compatibility_patch_sha256':M['compatibility_patch_sha256'],'keyboard_fix_included':M['keyboard_fix_included'],'crash_fix_included':M['crash_fix_included'],'configuration':'release','actual_products':str(products),'original_swift_elf_sha256':sha(native),'apk_sha256':sha(apk),'native_libraries':receipts,'asset_tar_sha256':assetsha,'icons':icons,'metadata':{k:info[k] for k in ('CFBundleIdentifier','CFBundleVersion','CFBundleShortVersionString','SOURCE')},'api_credentials_present':False,'real_sample_run':False,'phone_performance_measured':False,'scope':'R4 optimized ARM64 preview, debug-keystore signing; accepted #4558/#4080 source included; app gitlink fast-forward four official commits; no sample/device or login test.'})

if __name__=='__main__':
 p=argparse.ArgumentParser();sub=p.add_subparsers(dest='command',required=True)
 s=sub.add_parser('source');s.add_argument('app',type=Path);s.add_argument('phase',choices=('pre','post'))
 g=sub.add_parser('graph');g.add_argument('evidence',type=Path)
 a=sub.add_parser('apk');a.add_argument('apk',type=Path);a.add_argument('scratch',type=Path);a.add_argument('products',type=Path);a.add_argument('evidence',type=Path)
 x=p.parse_args()
 if x.command=='source':source(x.app.resolve(),x.phase)
 elif x.command=='graph':graph(x.evidence.resolve())
 else:inspect_apk(x.apk.resolve(),x.scratch.resolve(),x.products.resolve(),x.evidence.resolve())
