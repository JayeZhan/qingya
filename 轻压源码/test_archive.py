"""Exercise the installed engine in private temporary directories without altering user files."""
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
import sys
import zipfile
import secrets
from concurrent.futures import ThreadPoolExecutor

APP = Path.home()/'Applications/轻压.app'
ENGINE = Path(os.environ.get('QING_ENGINE',APP/'Contents/Helpers/QingEngine'))
RUN = (['/usr/bin/arch','-x86_64'] if os.environ.get('QING_INTEL') else [])+[str(ENGINE)]


def job(mode, *paths, **kwargs):
    data=dict(mode=mode,paths=list(map(str,paths)),**kwargs)
    process=subprocess.run(RUN,
                           env={'PATH':'/usr/bin:/bin','LANG':'en_US.UTF-8'},input=json.dumps(data)+'\n',capture_output=True,text=True,timeout=90)
    assert process.returncode==0,process.stderr
    result=json.loads(process.stdout.splitlines()[-1])
    return result


def handle(mode,*paths,**kwargs):
    result=job(mode,*paths,**kwargs)
    assert result.get('done'), result
    if mode=='list': return result['entries']
    if mode=='test':return result['details']
    return Path(result['outputs'][0])


class ArchiveTest(unittest.TestCase):
    def setUp(self):
        folder=tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root=Path(folder.name).resolve()
        self.src=self.root/'测试文件夹'
        self.dest=self.root/'输出'
        self.dest.mkdir()
        self.src.mkdir()
        (self.src/'空目录').mkdir()
        (self.src/'.DS_Store').write_bytes(b'-')
        (self.src/'说明?.txt').write_text('正确内容')
        (self.src/'说明_.txt').write_text('保留')
        (self.src/'._隐藏文件').write_bytes(b'normal')
        self.pw='测 试!'+secrets.token_hex(8)

    def tearDown(self):
        self.assertEqual(list(self.root.rglob('.qingya-*')),[])

    def make(self,fmt='zip',**kw):
        return handle('create',self.src,format=fmt,dest=str(self.dest),**kw)

    def checkResult(self,p):
        self.assertTrue((p/'空目录').is_dir())
        self.assertFalse((p/'.DS_Store').exists())
        self.assertEqual((p/'说明_ (2).txt').read_text(),'正确内容')
        self.assertEqual((p/'说明_.txt').read_text(),'保留')
        self.assertEqual((p/'._隐藏文件').read_bytes(),b'normal')

    def test_roundtrip(self):
        for fmt in ('zip','7z','tar','tar.gz','tar.xz','tar.bz2'):
            with self.subTest(format=fmt):
                p=self.make(fmt)
                self.assertTrue(handle('test',p))
                self.assertEqual(len(handle('list',p)),5)
                self.checkResult(handle('extract',p))

    def test_multiple_sources(self):
        a=self.root/"a' $(no).md"
        a.write_text('A')
        b=self.root/'@列表.txt'
        b.write_text('B')
        p=handle('create',a,b,self.src,name='选中项目',dest=str(self.dest))
        self.assertEqual(p.name,'选中项目.zip')
        q=handle('extract',p)
        self.assertEqual((q/a.name).read_text(),'A')
        self.assertEqual((q/b.name).read_text(),'B')
        self.checkResult(q/self.src.name)

    def test_aes(self):
        for fmt in ('7z','zip'):
            with self.subTest(format=fmt):
                self.pw=('测 试!' if fmt=='7z' else 'Z !')+secrets.token_hex(8)
                p=self.make(fmt,password=self.pw)
                self.assertTrue(job('extract',p).get('needPassword'))
                self.assertTrue(job('test',p,password='wrong').get('needPassword'))
                self.assertTrue(job('extract',p,password='wrong').get('needPassword'))
                self.assertTrue(handle('test',p,password=self.pw))
                if fmt=='7z': self.assertTrue(job('list',p).get('needPassword'))
                else:
                    files=[r for r in handle('list',p) if not r['dir']]
                    self.assertTrue(all(r['encrypted'] and 'AES-256' in r['method'] for r in files))
                self.checkResult(handle('extract',p,password=self.pw))

    def test_volumes(self):
        payload=os.urandom(2300000)
        (self.src/'big.bin').write_bytes(payload)
        for fmt in ('zip','7z'):
            with self.subTest(format=fmt):
                self.pw=('测 试!' if fmt=='7z' else 'Z !')+secrets.token_hex(8)
                p=self.make(fmt,volume=1,password=self.pw)
                volumes=sorted(p.iterdir())
                self.assertEqual(len(volumes),3)
                self.assertTrue(handle('test',volumes[0],password=self.pw))
                dest=handle('extract',volumes[2],password=self.pw,dest=str(self.dest))
                self.checkResult(dest)
                self.assertEqual((dest/'big.bin').read_bytes(),payload)
                volumes[1].unlink()
                self.assertIn('error',job('test',volumes[0],password=self.pw))
                self.assertIn('error',job('extract',volumes[0],password=self.pw))

    def test_select_preview(self):
        for fmt in ('7z','zip','tar.gz'):
            with self.subTest(format=fmt):
                p=self.make(fmt)
                rel='测试文件夹/说明_ (2).txt'
                q=handle('extract',p,selected=[rel])
                self.assertEqual([f.relative_to(q).as_posix() for f in q.rglob('*') if f.is_file()],[rel])
                self.assertEqual(handle('preview',p,selected=[rel]).read_text(),'正确内容')

    def test_edit(self):
        extra=self.root/'新增.txt'
        extra.write_text('new')
        for fmt in ('7z','zip'):
            with self.subTest(format=fmt):
                p=self.make(fmt)
                old=p.read_bytes()
                q=handle('edit',p,action='add',add=[str(extra)])
                self.assertIn('新增.txt',[r['path'] for r in handle('list',q)])
                q=handle('edit',q,action='rename',selected=['新增.txt'],newName='新.txt')
                self.assertIn('新.txt',[r['path'] for r in handle('list',q)])
                q=handle('edit',q,action='remove',selected=['新.txt'])
                self.assertNotIn('新.txt',[r['path'] for r in handle('list',q)])
                self.assertEqual(p.read_bytes(),old)

    def test_windows_metadata(self):
        import struct
        src=self.src
        (src/'__MACOSX').mkdir()
        (src/'__MACOSX'/'skip').write_text('skip')
        (src/'._附加').write_bytes(bytes.fromhex('0005160700020000')+bytes(60))
        (src/'NUL.txt').write_text('名字')
        (src/'空白').touch()
        payload=os.urandom(1600000)
        (src/'数据.bin').write_bytes(payload)
        before={f.name:f.read_bytes() for f in src.iterdir() if f.is_file()}
        p=handle('windows',src)
        self.assertEqual(p.name,src.name+'.zip')
        with zipfile.ZipFile(p) as z:
            self.assertIsNone(z.testzip())
            data=p.read_bytes()
            for e in z.infolist():
                self.assertNotIn('__MACOSX',e.filename)
                self.assertNotIn('._附加',e.filename)
                self.assertEqual(e.create_system,0)
                self.assertEqual(e.extra,b'')
                self.assertEqual(e.compress_type,0 if e.is_dir() else 8)
                self.assertTrue(e.flag_bits&2048)
                self.assertTrue(struct.unpack_from('<H',data,e.header_offset+6)[0]&2048)
            self.assertEqual(z.read(src.name+'/数据.bin'),payload)
            self.assertEqual(z.read(src.name+'/_NUL.txt'),'名字'.encode())
        subprocess.run(['/usr/bin/bsdtar','-xf',p,'-C',self.dest],check=True)
        self.checkResult(self.dest/src.name)
        self.assertEqual(before,{f.name:f.read_bytes() for f in src.iterdir() if f.is_file()})
        self.assertEqual(handle('windows',src).name,src.name+' 2.zip')
        (src/'soft').symlink_to(src/'空白')
        self.assertIn('error',job('windows',src))

    def test_legacy_gbk(self):
        z=self.root/'old.zip'
        with zipfile.ZipFile(z,'w') as f:f.writestr('ABCDEFGH.txt','正确内容')
        z.write_bytes(z.read_bytes().replace(b'ABCDEFGH','中文报告'.encode('gbk')))
        self.assertEqual(handle('list',z)[0]['path'],'中文报告.txt')
        self.assertEqual(handle('list',z,encoding=936)[0]['path'],'中文报告.txt')
        folder=handle('extract',z,encoding=936)
        self.assertEqual((folder/'中文报告.txt').read_text(),'正确内容')

    def test_zip_password_limit(self):
        reply=job('create',self.src,format='zip',password=self.pw)
        self.assertIn('7Z',reply['error'])
        self.assertFalse((self.root/'测试文件夹.zip').exists())

    def test_store(self):
        payload=b'12345678'*15000
        src=self.src/'数据.bin'
        src.write_bytes(payload)
        for fmt in ('zip','7z'):
            for pw in ('','t !'+secrets.token_hex(8)):
                with self.subTest(fmt=fmt,encrypted=bool(pw)):
                    p=handle('create',src,dest=str(self.dest),format=fmt,level=0,password=pw)
                    info=handle('list',p,password=pw)[0]
                    self.assertIn('Store' if fmt=='zip' else 'Copy',info['method'])
                    self.assertGreaterEqual(p.stat().st_size,len(payload))
                    self.assertEqual((handle('extract',p,password=pw)/src.name).read_bytes(),payload)

    def test_duplicate_paths(self):
        p=self.root/'重复.zip'
        with zipfile.ZipFile(p,'w') as z:
            z.writestr('aa.txt',b'1')
            z.writestr('bb.txt',b'2')
        p.write_bytes(p.read_bytes().replace(b'bb.txt',b'aa.txt'))
        self.assertIn('error',job('list',p))
        self.assertCountEqual([f.read_bytes() for f in handle('extract',p).iterdir()],[b'1',b'2'])

    def test_invalid(self):
        a=self.root/'坏包.zip'
        a.write_bytes(b'not an archive')
        for cmd in ('extract','test'):
            self.assertIn('error',job(cmd,a))
        self.assertFalse(a.with_suffix('').exists())
        p=self.make()
        data=p.read_bytes()
        p.write_bytes(data[:len(data)//2])
        for cmd in ('extract','test'):
            self.assertIn('error',job(cmd,p))

    def test_no_escape_or_links(self):
        p=self.root/'非正常路径.zip'
        with zipfile.ZipFile(p,'w') as z: z.writestr('../outside.txt','bad path')
        self.assertIn('error',job('extract',p))
        self.assertFalse((self.root/'outside.txt').exists())
        (self.src/'soft').symlink_to(self.src/'说明_.txt')
        self.assertIn('error',job('create',self.src))
        self.assertIn('error',job('create',self.src,dest=str(self.src)))
        self.assertFalse((self.root/'测试文件夹.zip').exists())

    def test_concurrent(self):
        p=self.make()
        with ThreadPoolExecutor(3) as pool:
            outputs=list(pool.map(lambda _:handle('extract',p),range(3)))
        self.assertEqual(len(set(outputs)),3)
        for f in outputs:self.checkResult(f)

    def test_rar_if_fixture_available(self):
        fixture=os.environ.get('QING_RAR_FIXTURE')
        if not fixture: self.skipTest('Pass a libarchive test_read_format_rar5_compressed.rar fixture for this test')
        p=Path(fixture).resolve()
        self.assertTrue(handle('test',p))
        self.assertTrue(any(r['path']=='test.bin' for r in handle('list',p)))
        result=handle('extract',p,dest=str(self.dest))
        self.assertEqual((result/'test.bin').stat().st_size,1200)


if __name__=='__main__':
    unittest.main(verbosity=2)
