FastCGI for Flow
================

This is a test for FastCGI implementation for Flow language.

To run FastCGI server, there is a native method `runFastCGIServer()`,
which is implemented in Java backend.

To build the example as a JAR, run this from the repository root:

```sh
bin/flowc1 tests/fcgi.flow jar=fcgi.jar
```

On Windows, use `bin\flowc1.bat` with the same arguments.

Next, you have to enable FastCGI in web server. It depends on server, of course.

In Apache2 you have to add something like this into config file (for use mod_fastcgi):

```

<IfModule mod_fastcgi.c>
    Alias /ttt /Applications/MAMP/htdocs/app.sh
    Action ttt /ttt
    FastCgiExternalServer /Applications/MAMP/htdocs/app.sh -host 127.0.0.1:9000
</IfModule>

```

if you use mod_fcgid then you you have to add something like:

```

<IfModule fcgid_module>
    <Location /ttt>
        SetHandler "proxy:fcgi://127.0.0.1:9000#"
    	Order allow,deny
        Allow from all
    </Location>
</IfModule>

```

Also add or uncomment:
LoadModule proxy_module modules/mod_proxy.so
LoadModule proxy_fcgi_module modules/mod_proxy_fcgi.so


`/Application/MAMP/htdocs/` path must exist, according to (documentation)[https://github.com/FastCGI-Archives/mod_fastcgi/blob/master/CONFIG.md#FastCgiExternalServer],
but `app.sh` doesn't.

Apache will expect that FastCGI server is being started independently.

For a proxy on the same host, start the Java responder with:

```
java -Dflow.fastcgi.bindAddress=127.0.0.1 -jar fcgi.jar
```

The example uses port 9000; pass `port=9001` after the JAR name to change it.
Omitting `flow.fastcgi.bindAddress` retains the default of listening on all
interfaces. Only the trusted web server should be able to connect to this
port; for a remote proxy, select the appropriate local interface and restrict
access to the proxy in the network configuration.

The single-threaded responder buffers each request for the Flow callback.
The following JVM properties accept positive decimal integers. The body limit
and idle read timeout are opt-in: omit the corresponding property to disable
it. An explicitly configured zero is invalid.

| Property | Default | Applies to |
| --- | ---: | --- |
| `flow.fastcgi.maxBodyBytes` | No responder limit | Total bytes of request body |
| `flow.fastcgi.maxParamsBytes` | 262144 (256 KiB) | Total encoded CGI parameter bytes per request |
| `flow.fastcgi.readTimeoutMillis` | No timeout | Idle time waiting for the proxy to send more data, in milliseconds |

If the JVM runs with the legacy Java Security Manager enabled, add this
read permission to the application’s existing policy grant:

```java
permission java.util.PropertyPermission "flow.fastcgi.*", "read";
```

This permission is needed even if no FastCGI properties are set. Java checks
permission before reporting whether a property is present. A denied read stops
startup so a configured bind address or lower limit cannot silently be replaced
by its default. No policy change is needed with the Security Manager disabled.

Set the proxy's request limits to match what the application accepts. If an
input stream exceeds a limit or a read times out, the responder closes that
connection and accepts the next one.

An invalid port or JVM setting, or a failure to bind the listener, raises an
exception from `runFastCGIServer`. If the request callback throws a runtime
exception, the responder reports its type, causes and stack locations on
standard error and uses the `onError` callback to produce the response.
Exception messages and request values are omitted from this diagnostic.

Requests to http://127.0.0.1/ttt will be forwarded to the responder.

To run the functional check on Unix, use Python 3, a JDK (21 or newer),
`cgi-fcgi` and `lighttpd` with `mod_fastcgi` (packages `libfcgi-bin` and
`lighttpd` on Debian/Ubuntu). Both executables must be on `PATH`. From the repository root:

```sh
python3 tests/fcgi.py
```

The check compiles `tests/fcgi.flow` against the current Java runtime sources,
starts it on a loopback port, and checks the status, content type and receipt
(method, path, query and SHA-256 of the body as received by Flow). It sends a
GET, a UTF-8 POST and one 20 MiB text-file POST with default input settings,
then a POST at a small configured body limit and a GET with an idle timeout set.

For multi-record output, an HTTP client posts a 73,728-byte UTF-8 document to
`/echo` through a one-request lighttpd proxy. It compares the entire response
body byte for byte. For input parameters, `cgi-fcgi` supplies the reference
GET receipt. An offline build of the same Flow program uses a test native host
to pass the same parameters to the Java request reader in one record or two,
with the query value spanning the boundary. Both Flow callbacks must return
the complete reference response. The offline build does not open a socket.
