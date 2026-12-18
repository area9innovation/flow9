"""Run from any directory with Python 3 and JDK 21+: python3 tests/java/file_natives/test.py
Node 22+ additionally checks the uploaded files with Fetch.
"""
from contextlib import contextmanager
from email import policy
from email.parser import BytesParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Thread
from uuid import UUID
import zipfile


here = Path(__file__).resolve().parent
root = here.parents[2]
main = 'tests.java.file_natives.files.files'
node = shutil.which('node')
fetch_probe = 'typeof Request === "function" && parseInt(process.versions.node) >= 22'
if not node or subprocess.run([node, '-p', fetch_probe], capture_output=True).stdout.strip() != b'true':
    node = None
    print('Skipped Fetch upload checks (need Node 22+ with Fetch)')
binary = b'\x00\x80\xff\r\n'
# The Windows Java launcher may convert command-line arguments through the system code page.
upload_name = 'café 50% draft.bin' if os.name == 'posix' else 'cafe 50% draft.bin'
uploads = {'/upload': ('note.txt', b'hello'), '/upload-file': (upload_name, binary)}
if os.name == 'posix':
    uploads.update({
        '/upload-quote': ('report "draft".bin', binary),
        '/upload-backslash': (r'set\notes.bin', binary),
        '/upload-combined': (r'café 50% "draft"\notes.bin', binary),
    })
archive = io.BytesIO()
with zipfile.ZipFile(archive, 'w') as z:
    z.writestr('notes/one.txt', 'one')
    z.writestr('notes/two.txt', 'two')


class Fixtures(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers['Content-Length']))
        content_type = self.headers['Content-Type'].encode('ascii')
        message = BytesParser(policy=policy.default).parsebytes(b'Content-Type: ' + content_type + b'\r\n\r\n' + body)
        assert message.get_content_type() == 'multipart/form-data' and not message.defects
        boundary = UUID(message.get_boundary())
        assert boundary.version == 4 and boundary not in self.server.upload_boundaries
        self.server.upload_boundaries.add(boundary)
        field, attachment = message.iter_parts()
        assert field.get_param('name', header='content-disposition') == 'notes+%5B1%5D'
        assert field.get_payload(decode=True) == b'a%2Bb+%26+c'
        assert attachment.get_param('name', header='content-disposition') == 'binaryFile'
        name, content = uploads[self.path]
        assert attachment.get_payload(decode=True) == content
        # Check the wire header directly: email treats literal backslashes as MIME escapes.
        wire_name = name.replace('"', '%22')
        disposition = f'Content-Disposition: form-data; name="binaryFile"; filename="{wire_name}"'
        assert disposition.encode('utf-8') in body.split(b'\r\n'), name
        if '\\' not in name:
            assert attachment.get_filename() == wire_name
        if node:
            subprocess.run([node, here / 'upload.mjs', self.headers['Content-Type'], name, content.hex()],
                           input=body, check=True, timeout=10)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'ok')

    def do_GET(self):
        if self.path in ('/redirect', '/multiple-choices', '/data?start'):
            self.send_response(300 if self.path == '/multiple-choices' else 302)
            self.send_header('Location', '?result' if self.path == '/data?start' else self.server.delivery)
            self.end_headers()
            return
        contents = {'/data': b'hello', '/data?result': b'hello', '/archive': archive.getvalue()}
        if self.path not in contents:
            self.send_error(404)
            return
        self.send_response(200)
        if self.path != '/data':  # Exercise the byte limit with and without a declared length.
            self.send_header('Content-Length', str(len(contents[self.path])))
        self.end_headers()
        self.wfile.write(contents[self.path])

    def log_message(self, *args):
        pass


@contextmanager
def serve(delivery=None):
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixtures) as server:
        server.delivery = delivery
        server.upload_boundaries = set()
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            yield f'http://127.0.0.1:{server.server_port}'
        finally:
            server.shutdown()


with TemporaryDirectory() as tmp, serve() as mirror, serve(mirror + '/data') as origin:
    work = Path(tmp).resolve()
    slots, generated, classes, exports = [work / name for name in ('slots', 'generated', 'classes', 'exports')]
    for directory in (slots, generated, classes, exports):
        directory.mkdir(mode=0o700)
    subprocess.run(['java', '-jar', root / 'tools/flowc/flowc.jar', 'server=0', f'obj={work}/obj',
                    f'java={generated}', 'tests/java/file_natives/files.flow'], cwd=root, check=True)
    libs = str(root / 'platforms/java/lib/*')
    subprocess.run(['javac', '-encoding', 'UTF-8', '-cp', libs, '-sourcepath',
                    os.pathsep.join(map(str, (generated, root / 'platforms/java'))), '-d', classes,
                    generated / (main.replace('.', '/') + '.java'), *sorted(here.glob('*.java'))], check=True)
    cp = str(classes) + os.pathsep + libs

    def flow(mode, dest, path='/data', properties=(), storage=slots, **args):
        cmd = ['java', f'-Djava.io.tmpdir={storage}', *['-Dflow.' + p for p in properties], '-cp', cp,
               main, 'mode=' + mode, f'url={origin}{path}', f'dest={dest}', *[f'{k}={v}' for k, v in args.items()]]
        result = subprocess.run(cmd, cwd=work, capture_output=True, text=True, timeout=30)
        if result.returncode or 'PASS ' + mode not in result.stdout.splitlines():
            raise AssertionError(f'{mode} {path}: {result.stdout}{result.stderr}')

    marker = work / 'slot-path'
    exact = ('zip.maxEntries=2', 'zip.maxEntryBytes=3', 'zip.maxBytes=6')
    flow('slot', marker, '/archive', exact)
    flow('reuse', marker)
    slot = Path(marker.read_text())
    if os.name == 'posix':
        assert stat.S_IMODE(slot.stat().st_mode) == 0o600
        assert stat.S_IMODE(slot.parent.stat().st_mode) == 0o700
        assert stat.S_IMODE((slot.parent / 'result/notes/one.txt').stat().st_mode) == 0o600
    for limit in ('zip.maxEntries=1', 'zip.maxEntryBytes=2', 'zip.maxBytes=5'):
        flow('zip-limit', work / 'output', properties=[limit], archive=slot)
    flow('zip-retry', work / 'retry', archive=slot)
    flow('invalid', '')
    for path, (name, content) in uploads.items():
        if path == '/upload':  # Flow creates the temporary file itself.
            flow('upload', '', path)
        else:
            source = work / name
            source.write_bytes(content)
            flow('upload', source, path)
    if node:
        print('Fetch upload checks passed')

    export = exports / 'shared.txt'
    flow('download', 'relative.txt', '/redirect', ['download.maxBytes=5'])
    flow('download', 'preferred.txt', '/multiple-choices')
    flow('download', export, '/data?start')
    if os.name == 'posix':
        assert stat.S_IMODE(export.stat().st_mode) == 0o600
    root_limit = f'download.root={exports}'
    flow('download', export, properties=[root_limit], storage=work / 'unavailable')
    flow('download', export, '/redirect', [root_limit, f'download.origins={origin},{mirror}'])
    outside = work / 'relative.txt'
    outside.write_text('previous')
    flow('download-error', outside, properties=[root_limit])
    export.write_text('previous')
    flow('download-error', export, '/redirect', [f'download.origins={origin}'])
    flow('download-error', export, '/multiple-choices', [f'download.origins={origin}'])
    flow('download-error', export, properties=[f'download.origins={mirror}'])
    flow('download-error', export, '/missing?fixture-query')
    for path in ('/data', '/data?result'):
        flow('download-error', export, path, ['download.maxBytes=4'])
    assert list(exports.iterdir()) == [export]

    # OS metadata and an open handle to the old inode are not visible through Flow.
    store = subprocess.check_output(['stat', '-f', '-c', '%T', work], text=True).strip() if sys.platform == 'linux' else ''
    if store in ('ext2/ext3', 'tmpfs', 'xfs', 'btrfs') and Path('/usr/bin/python3').is_file():
        acl_cases = (False, True) if shutil.which('setfacl') else (False,)
        for mode in (0o240, 0o260, 0o440, 0o640):
            for named_acl in acl_cases:
                export.unlink()
                export.write_bytes(b'previous')
                with export.open('rb') as previous:
                    if named_acl:
                        subprocess.run(['setfacl', '-m', f'g::---,g:{os.getgid()}:r--', export], check=True)
                    export.chmod(mode)
                    owner = export.stat()
                    acl = os.getxattr(export, 'system.posix_acl_access') if named_acl else None
                    flow('download', export, writeOnly=1)
                    updated = export.stat()
                    assert (updated.st_uid, updated.st_gid, updated.st_mode) == (owner.st_uid, owner.st_gid, owner.st_mode)
                    if named_acl:
                        assert os.getxattr(export, 'system.posix_acl_access') == acl
                    assert previous.read() == b'previous'
                export.chmod(0o600)
                assert export.read_bytes() == b'hello'
        export.write_text('previous')
        export.chmod(0o640)
        os.setxattr(export, 'user.fixture', b'preserve')
        flow('download-error', export)
        assert stat.S_IMODE(export.stat().st_mode) == 0o640 and os.getxattr(export, 'user.fixture') == b'preserve'
        assert list(exports.iterdir()) == [export]
        print('Linux shared export checks passed; named ACLs:', True in acl_cases)
    else:
        print('Skipped shared export checks (need supported Linux storage and system Python)')

    subprocess.run(['java', f'-Djava.io.tmpdir={work}/unavailable', '-cp', cp, 'FileHandleTest', origin + '/data'], cwd=work, check=True)
    subprocess.run(['java', '-cp', cp, 'com.area9innovation.flow.WindowsDirectoryPrivacyTest'], check=True)
    print('Flow file native checks passed')
