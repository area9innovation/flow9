FastCGI for Flow
================

This is a test for FastCGI implementation for Flow language.

To run FastCGI server, there is a native method `runFastCGIServer()`,
which is implemented in Java backend.

If you use in your code, you have to compile JAR file.
Please see [build-fcgi.sh](build-fcgi.sh)([build-fcgi.bat](build-fcgi.bat))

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

The port comes from the Flow program. Omitting `flow.fastcgi.bindAddress`
retains the default of listening on all interfaces. Only the trusted web
server should be able to connect to this port; for a remote proxy, select
the appropriate local interface and restrict access to the proxy in the
network configuration.

The single-threaded responder buffers each request for the Flow callback.
The following JVM properties accept positive decimal integers:

| Property | Default | Applies to |
| --- | ---: | --- |
| `flow.fastcgi.maxBodyBytes` | 16777216 (16 MiB) | Total bytes of request body |
| `flow.fastcgi.maxParamsBytes` | 262144 (256 KiB) | Total encoded CGI parameter bytes per request |
| `flow.fastcgi.readTimeoutMillis` | 60000 (60 s) | Idle time waiting for the proxy to send more data |

Set the proxy's request limits to match what the application accepts. If an
input stream exceeds a limit or a read times out, the responder closes that
connection and accepts the next one.

Requests to http://127.0.0.1/ttt will be forwarded to the responder.

To run the record I/O check from the repository root without a web server:

```sh
classes=$(mktemp -d)
javac -cp platforms/java -d "$classes" tests/java/fastcgi/FastCgiRecordTest.java
java -cp "$classes" com.area9innovation.flow.FastCgiRecordTest
```
