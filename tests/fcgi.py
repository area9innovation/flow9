"""Run the Java-target Flow example with a FastCGI client on loopback."""

from contextlib import contextmanager
import hashlib
from http.client import HTTPConnection
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
JAVA = ROOT / 'platforms/java'
TEST_JVM = ('java', '-Dfile.encoding=UTF-8')
CGI_FCGI = shutil.which('cgi-fcgi')
LIGHTTPD = shutil.which('lighttpd')


def compile_example(work, *, offline=False):
    generated = work / 'generated'
    classes = work / 'classes'
    host = ['java-sub-host=FastCgi=FcgiParameterLayouts'] if offline else []
    fixtures = [ROOT / 'tests/FcgiParameterLayouts.java'] if offline else []
    subprocess.run([ROOT / 'bin/flowc1', 'server=0', 'tests/fcgi.flow', f'java={generated}', *host],
                   cwd=ROOT, check=True)
    libraries = str(JAVA / 'lib/*')
    subprocess.run(['javac', '-encoding', 'UTF-8', '-classpath', libraries,
                    '-sourcepath', JAVA, '-d', classes, *generated.rglob('*.java'), *fixtures], check=True)
    return os.pathsep.join([str(classes), libraries])


@contextmanager
def responder(work, classpath, *settings):
    cmd = [*TEST_JVM, '-Dflow.fastcgi.bindAddress=127.0.0.1', *settings,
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
    return result.stdout


def check_echo(work, address):
    # One request through lighttpd's FastCGI proxy, without starting another listener.
    host, port = address.split(':')
    config = work / 'lighttpd.conf'
    config.write_text(f'''server.modules = ( "mod_fastcgi" )
server.document-root = env.TEST_DOCROOT
fastcgi.server = ( "/echo" => (( "host" => "{host}", "port" => {port}, "check-local" => "disable" )) )
''')
    orders = ''.join(f'Order {n:04d}: café\n' for n in range(4096)).encode()
    if len(orders) <= 65535:
        raise AssertionError('The echo fixture must span more than one stdout record')
    client_socket, proxy_socket = socket.socketpair()
    with client_socket, proxy_socket, subprocess.Popen([LIGHTTPD, '-1', '-f', config], stdin=proxy_socket,
                                                       env={**os.environ, 'TEST_DOCROOT': str(work)}) as proxy:
        proxy_socket.close()
        try:
            client_socket.settimeout(15)
            client = HTTPConnection('localhost')
            client.sock = client_socket
            headers = {'Content-Type': 'text/plain; charset=utf-8', 'Connection': 'close'}
            client.request('POST', '/echo', orders, headers)
            with client.getresponse() as response:
                if response.status != 200 or response.getheader('Content-Type') != 'text/plain':
                    raise AssertionError(f'/echo: HTTP {response.status}, headers: {response.getheaders()}')
                received = response.read()
                if received != orders:
                    raise AssertionError(f'/echo: expected {len(orders)} exact bytes, received {len(received)} bytes')
            if proxy.wait(timeout=15) != 0:
                raise RuntimeError('lighttpd failed')
        finally:
            proxy.terminate()


def main():
    if not CGI_FCGI:
        raise SystemExit('The FastCGI check needs cgi-fcgi on PATH')
    if not LIGHTTPD:
        raise SystemExit('The FastCGI check needs lighttpd on PATH')
    text = 'A cup of café ☕'.encode()
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        classpath = compile_example(work)
        with responder(work, classpath) as address:
            reference_receipt = check_request(address, 'GET', 'page=1', b'')
            check_request(address, 'POST', 'order=coffee', text)
            check_echo(work, address)
            # One 20 MiB text file, with only a checksum in the response.
            line = b'0123456789abcde\n'
            check_request(address, 'POST', 'upload=notes', line * (20 * 1024 * 1024 // len(line)))
        with responder(work, classpath, f'-Dflow.fastcgi.maxBodyBytes={len(text)}',
                       '-Dflow.fastcgi.maxParamsBytes=512', '-Dflow.fastcgi.readTimeoutMillis=2000') as address:
            check_request(address, 'POST', 'order=coffee', text)
            check_request(address, 'GET', 'page=2', b'')
        offline = compile_example(work / 'offline', offline=True)
        subprocess.run([*TEST_JVM, '-cp', offline, 'tests.fcgi.fcgi', 'port=0'], input=reference_receipt,
                       check=True, timeout=15)
    print('FastCGI Flow request and response checks passed')


if __name__ == '__main__':
    main()
