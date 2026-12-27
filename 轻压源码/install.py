"""Build the native universal app. Python is only used by the developer to drive the build."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import concurrent.futures
import shutil
import subprocess
import tempfile
import uuid

ROOT=Path(__file__).resolve().parent
HOME=Path.home()
TITLE='轻压'
VERSION='2.2'
APP=HOME/'Applications'/(TITLE+'.app')
IDENT='local.qingya.archive'
ACTIONS={'windows':'压缩为 Windows 兼容 ZIP','create':'轻压 · 新建压缩包…','extract':'轻压 · 智能解压','list':'轻压 · 浏览与提取…','test':'轻压 · 检查完整性'}
BASE=ROOT/'FinderBase.plist'
REG='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
HASH='b6f17920b4240940461dac8ef4009891881ac44d2a5ead625ede2ec8472185dd'


def command(*args):
    subprocess.run(list(map(str,args)),check=True)


def plist(p,body):
    p.write_bytes(plistlib.dumps(body))


def read(p):
    return plistlib.loads(p.read_bytes())



def recipe(mode,title):
    item=read(BASE)
    info=item['info']
    doc=item['doc']
    item['mode']=mode
    if mode=='windows':return item
    info['CFBundleName']=title
    info['CFBundleIdentifier']=IDENT+'.'+mode
    service=info['NSServices'][0]
    service['NSMenuItem']={'default':title}
    service['NSSendFileTypes']=['public.item' if mode=='create' else 'public.data']
    action=doc['actions'][0]['action']
    for key in ['UUID','InputUUID','OutputUUID']:
        action[key]=str(uuid.uuid5(uuid.NAMESPACE_URL,IDENT+'.'+mode+key)).upper()
    meta=doc['workflowMetaData']
    for key in ('inputTypeIdentifier','serviceInputTypeIdentifier'):
        meta[key]='com.apple.Automator.fileSystemObject'
    return item


def compile_arch(tmp,arch):
    folder=tmp/arch
    folder.mkdir()
    vendor=ROOT/'vendor'/('7z2606-mac.tar.xz' if arch=='arm64' else '7z2606-mac-x64.tar.xz')
    digest=HASH if arch=='arm64' else '3af68b124052da7fc2a246c96b0bea6a68bfee389baa788f4cead1a133445586'
    if hashlib.sha256(vendor.read_bytes()).hexdigest()!=digest:raise ValueError('7-Zip 摘要不匹配')
    command('/usr/bin/tar','-xJf',vendor,'-C',folder,'7zz','License.txt','readme.txt')
    for name,files in [('QingEngine',['Native.swift','Zip.swift','Archive.swift']),('Qing',['Qing.swift','FinderActions.swift','Guide.swift'])]:
        command('/usr/bin/swiftc','-swift-version','5','-O','-whole-module-optimization',
                '-target',arch+'-apple-macosx14.0','-module-name',name,
                *[ROOT/f for f in files],'-o',folder/name)



GUIDE_TOPICS={
    '快速上手':'start', '新建压缩包':'create', '智能解压':'extract',
    '浏览与提取':'browse', '检查完整性':'test',
    '访达右键菜单':'finder', 'Windows 兼容 ZIP':'zip', '密码与分卷':'password',
    '换一台 Mac 安装':'move', '维护与卸载':'maintain', '常见问题':'faq', '版本与组件':'about',
}


def bundle_guide(res):
    """Build the offline reader and plain text export from the same guide."""
    text=(ROOT/'使用说明.md').read_text(encoding='utf-8')
    chapters=[]
    for section in text.split('\n## ')[1:]:
        lead,*pieces=section.split('\n### ')
        name,summary=lead.split('\n',1)
        articles=[]
        for item in pieces:
            heading,body=item.strip().split('\n',1)
            if not body.strip() or not heading.strip():raise ValueError(name)
            articles.append(dict(heading=heading.strip(),body=body.strip()))
        if not articles or not summary.strip():raise ValueError(name)
        chapters.append(dict(id=GUIDE_TOPICS[name],title=name,intro=summary.strip(),articles=articles))
    if [c['id'] for c in chapters]!=list(GUIDE_TOPICS.values()):
        raise ValueError('帮助目录和使用说明不匹配')
    (res/'Guide.json').write_text(json.dumps(chapters,ensure_ascii=False,indent=2),encoding='utf-8')
    shutil.copyfile(ROOT/'安装说明.txt',res/'安装说明.txt')


def build(tmp):
    pkg=tmp/APP.name
    base=pkg/'Contents'
    mac=base/'MacOS'
    helpdir=base/'Helpers'
    res=base/'Resources'
    for d in (mac,helpdir,res):d.mkdir(parents=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        tasks=[pool.submit(compile_arch,tmp,arch) for arch in ('arm64','x86_64')]
        icon=tmp/'Light.iconset'
        icon.mkdir()
        command('/usr/bin/swift',ROOT/'Icon.swift',icon)
        command('/usr/bin/iconutil','-c','icns',icon,'-o',res/'Light.icns')
        for task in tasks:task.result()
    for target in (helpdir/'7zz',helpdir/'QingEngine',mac/'Qing'):
        command('/usr/bin/lipo','-create',tmp/'arm64'/target.name,tmp/'x86_64'/target.name,'-output',target)
        for arch in ('arm64','x86_64'): command('/usr/bin/lipo',target,'-verify_arch',arch)
        if target.parent==helpdir:
            command('/usr/bin/codesign','--force','--sign','-','--timestamp=none',target)
    for s in ['License.txt','readme.txt']:shutil.copyfile(tmp/'arm64'/s,res/('7-Zip-'+s))
    bundle_guide(res)
    plist(res/'FinderActions.plist',[recipe(k,v) for k,v in ACTIONS.items()])
    plist(base/'Info.plist',dict(CFBundleName=TITLE,CFBundleDisplayName=TITLE,CFBundleIdentifier=IDENT,
        CFBundlePackageType='APPL',CFBundleVersion='4',CFBundleShortVersionString=VERSION,
        CFBundleExecutable='Qing',CFBundleIconFile='Light.icns',CFBundleDevelopmentRegion='zh_CN',
        NSHighResolutionCapable=True,NSPrincipalClass='NSApplication',LSMinimumSystemVersion='14.0',
        NSDesktopFolderUsageDescription='读写你在桌面上选择的文件和压缩包。',
        NSDownloadsFolderUsageDescription='读写你在下载文件夹中选择的文件和压缩包。',
        NSDocumentsFolderUsageDescription='读写你在文稿中选择的文件和压缩包。',
        NSRemovableVolumesUsageDescription='处理你选择的移动磁盘文件。',
        NSNetworkVolumesUsageDescription='处理你选择的网络磁盘文件。',
        CFBundleDocumentTypes=[dict(CFBundleTypeRole='Viewer',LSHandlerRank='Alternate',
            CFBundleTypeName='压缩包',LSItemContentTypes=['public.zip-archive','org.7-zip.7-zip-archive',
            'com.rarlab.rar-archive','public.tar-archive','org.gnu.gnu-zip-archive','public.bzip2-archive'])]))
    command('/usr/bin/codesign','--force','--sign','-',pkg)
    command('/usr/bin/codesign','--verify','--deep','--strict',pkg)
    return pkg


def replace(product,dest,ident):
    dest.parent.mkdir(parents=True,exist_ok=True)
    if dest.is_symlink(): raise ValueError('Unexpected symlink: '+str(dest))
    with tempfile.TemporaryDirectory(dir=dest.parent,prefix='.qing-install-') as staging:
        path=Path(staging)/'incoming'
        shutil.copytree(product,path)
        original=Path(staging)/'old'
        if dest.exists():
            if read(dest/'Contents/Info.plist').get('CFBundleIdentifier')!=ident:
                raise RuntimeError('同名项目已存在，未改动：'+str(dest))
            dest.rename(original)
        try: path.rename(dest)
        except BaseException:
            if original.exists(): original.rename(dest)
            raise
    print('Installed',dest)



def deploy(pkg):
    command('/usr/bin/codesign','--verify','--deep','--strict',pkg)
    replace(pkg,APP,IDENT)
    command('/usr/bin/codesign','--verify','--deep','--strict',APP)
    command(REG,'-f',APP)
    command(APP/'Contents/MacOS/Qing','--install-actions')


def image(pkg,destination):
    with tempfile.TemporaryDirectory() as td:
        root=Path(td)/'stage'
        root.mkdir()
        shutil.copytree(pkg,root/pkg.name)
        (root/'Applications').symlink_to('/Applications')
        for name in ('安装说明.txt','7-Zip-License.txt'):
            shutil.copyfile(ROOT/'vendor'/name if name.startswith('7-') else ROOT/name,root/name)
        command('/usr/bin/codesign','--verify','--deep','--strict',root/pkg.name)
        output=Path(td)/'Qing.dmg'
        command('/usr/bin/hdiutil','create','-fs','HFS+','-format','UDZO','-srcfolder',root,'-volname',f'轻压 {VERSION}',output)
        command('/usr/bin/hdiutil','verify',output)
        destination.mkdir(exist_ok=True,parents=True)
        dmg=destination/f'轻压-{VERSION}-Universal.dmg'
        shutil.copyfile(output,dmg)
        (destination/(dmg.name+'.sha256')).write_text(hashlib.sha256(dmg.read_bytes()).hexdigest()+'  '+dmg.name+'\n')
        print('Created',dmg)


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--only-build',type=Path,metavar='DIRECTORY')
    parser.add_argument('--dmg',type=Path,metavar='DIRECTORY')
    parser.add_argument('--install',action='store_true')
    opts=parser.parse_args()
    with tempfile.TemporaryDirectory() as td:
        pkg=build(Path(td))
        if opts.only_build:replace(pkg,opts.only_build/pkg.name,IDENT)
        if opts.dmg:image(pkg,opts.dmg)
        if opts.install or not (opts.dmg or opts.only_build):deploy(pkg)
