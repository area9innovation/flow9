"""Run the Java-target Flow example with a FastCGI client on loopback."""

from contextlib import contextmanager
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
JAVA = ROOT / 'platforms/java'
CGI_FCGI = shutil.which('cgi-fcgi')


def compile_example(work):
    generated = work / 'generated'
    classes = work / 'classes'
    subprocess.run([ROOT / 'bin/flowc1', 'server=0', 'tests/fcgi.flow', f'java={generated}'],
                   cwd=ROOT, check=True)
    libraries = str(JAVA / 'lib/*')
    subprocess.run(['javac', '-encoding', 'UTF-8', '-classpath', libraries,
                    '-sourcepath', JAVA, '-d', classes, *generated.rglob('*.java')], check=True)
    return os.pathsep.join([str(classes), libraries])


@contextmanager
def responder(work, classpath, *settings):
    cmd = ['java', '-Dflow.fastcgi.bindAddress=127.0.0.1', *settings,
           '-cp', classpath, 'tests.fcgi.fcgi', 'port=0']
    log = work / 'server.log'
    with log.open('w') as out, subprocess.Popen(cmd, stdout=out, stderr=subprocess.STDOUT) as server:
        try:
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline and server.poll() is None:
                match = re.search(r'FastCGI server started .*localport=(\d+)\]', log.read_text())
                if match:
                    yield '127.0.0.1:' + match[1]
                    return
                time.sleep(0.05)
            raise RuntimeError('Responder did not start:\n' + log.read_text())
        finally:
            server.terminate()


def check_request(address, method, query, data):
    params = {'REQUEST_METHOD': method, 'SCRIPT_NAME': '/receipt', 'QUERY_STRING': query,
              'CONTENT_LENGTH': str(len(data))}
    if method == 'POST':
        params['CONTENT_TYPE'] = 'text/plain; charset=utf-8'
    with tempfile.TemporaryFile() as body:
        body.write(data)
        body.seek(0)
        result = subprocess.run([CGI_FCGI, '-bind', '-connect', address], env=params, stdin=body,
                                stdout=subprocess.PIPE, check=True, timeout=15)
    headers, _, receipt = result.stdout.partition(b'\r\n\r\n')
    expected = f'{method} /receipt?{query}\n{hashlib.sha256(data).hexdigest()}'.encode()
    required_headers = {b'Status: 200', b'Content-Type: text/plain'}
    if not required_headers.issubset(headers.splitlines()) or receipt != expected:
        raise AssertionError(f'{method} {query}: expected {expected!r}, received {result.stdout!r}')


def main():
    if not CGI_FCGI:
        raise SystemExit('The FastCGI check needs cgi-fcgi on PATH')
    text = 'A cup of café ☕'.encode()
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        classpath = compile_example(work)
        with responder(work, classpath) as address:
            check_request(address, 'GET', 'page=1', b'')
            check_request(address, 'POST', 'order=coffee', text)
            # One 20 MiB text file, with only a checksum in the response.
            line = b'0123456789abcde\n'
            check_request(address, 'POST', 'upload=notes', line * (20 * 1024 * 1024 // len(line)))
        with responder(work, classpath, f'-Dflow.fastcgi.maxBodyBytes={len(text)}',
                       '-Dflow.fastcgi.maxParamsBytes=512', '-Dflow.fastcgi.readTimeoutMillis=2000') as address:
            check_request(address, 'POST', 'order=coffee', text)
            check_request(address, 'GET', 'page=2', b'')
    print('FastCGI Flow request and response checks passed')


if __name__ == '__main__':
    main()
