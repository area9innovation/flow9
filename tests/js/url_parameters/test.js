// Run with the Flow JS build dependencies: mise exec -- node --test tests/js/url_parameters/test.js
const { after, test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const { execFileSync } = require('node:child_process');

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'flow-url-parameters-'));
after(() => fs.rmSync(dir, { recursive: true, force: true }));

function compile(target, args, source = 'parameters.flow') {
	const file = `${target}.js`;
	fs.copyFileSync(path.join(__dirname, source), path.join(dir, source));
	const jar = path.resolve(__dirname, '../../../tools/flowc/flowc.jar');
	execFileSync('java', ['-Xss32m', '-jar', jar, source, 'server=0', 'obj=obj', ...args,
		(target === 'browser' ? 'js=' : 'es6=') + file], { cwd: dir, stdio: 'inherit' });
	return path.join(dir, file);
}

const exportsArg = 'jslibrary=readParameter,parameterPairs,changeCached';

function loadPage(file, query, argv = []) {
	const url = new URL('https://example.invalid/app' + query);
	const page = {
		flowParams: null,
		location: { href: url.href, search: url.search },
		urlParameters: '?host=embedded&same=host',
		navigator: { userAgent: 'test', platform: 'Linux' }, matchMedia: () => ({ matches: false }),
		localStorage: { getItem: key => key === 'local-url-parameters' ? '{"book":"local","same":"stored"}' : null },
		console, process,
		require: name => name === 'nw.gui' ? { App: { argv } } : require(name),
	};
	page.window = page;
	page.global = page;
	vm.runInNewContext(fs.readFileSync(file, 'utf8'), page);
	return page.flowParams;
}

test('browser direct and cached lookups agree and decoded names survive forwarding', () => {
	const file = compile('browser', [exportsArg, 'jslibraryobject=flowParams']);
	const app = loadPage(file, '?part%2Bnumber=a%2Bb=c&notes=line%091&same=old&same=&bare');
	assert.deepEqual([...app.readParameter('same')], ['', '']);
	assert.deepEqual([...app.readParameter('host')], ['embedded', 'embedded']);
	assert.deepEqual([...app.readParameter('book')], ['local', '']);
	assert.deepEqual([...app.readParameter('part+number')], ['a+b=c', 'a+b=c']);
	const serializer = require(compile('writer', ['nodejs=1', 'jslibrary=forward'], 'forward.flow'));
	const forwarded = loadPage(file, serializer.forward(app.parameterPairs()));
	assert.deepEqual([...forwarded.readParameter('part+number')], ['a+b=c', 'a+b=c']);
	assert.deepEqual([...forwarded.readParameter('notes')], ['line\t1', 'line\t1']);
	app.changeCached('host', 'changed');
	assert.deepEqual([...app.readParameter('host')], ['changed', 'embedded']);
});

test('NW page query wins over literal startup arguments', () => {
	const file = compile('nw', ['nwjs=1', exportsArg, 'jslibraryobject=flowParams']);
	const app = loadPage(file, '?same=page', ['same=startup', 'other=+%20=b']);
	assert.deepEqual([...app.readParameter('same')], ['page', 'page']);
	assert.deepEqual([...app.readParameter('other')], ['+%20=b', '+%20=b']);
});

test('Node preserves literal argv in both lookups', () => {
	const file = compile('node', ['nodejs=1', exportsArg]);
	const script = "console.log(JSON.stringify(require(process.argv[1]).readParameter('sample')));";
	const out = execFileSync(process.execPath, ['-e', script, file, 'sample=old', 'sample=A+B%20C=D'], { encoding: 'utf8' });
	assert.deepEqual(JSON.parse(out), ['A+B%20C=D', 'A+B%20C=D']);
});

test('web module stringifies parsed fields and preserves own field names', () => {
	const handler = require(compile('webmodule', ['nodejs=1', 'webmodule=1']));
	for (const method of ['GET', 'POST']) {
		const fields = Object.assign(Object.create(null), {tags: ['one', 'two'], __id__: 'id', hx__closures__: 'tag'});
		const headers = {};
		handler({method, query: method === 'GET' ? fields : {}, body: method === 'POST' ? fields : {}},
			{set: (name, value) => { headers[name] = value; }});
		assert.deepEqual(headers, {'X-tags': 'one,two|one,two|7', 'X-__id__': 'id|id|2', 'X-hx__closures__': 'tag|tag|3'});
	}
});
