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

function loadPage(file, query, argv = [], hostQuery = '?host=embedded&same=host') {
	const url = new URL('https://example.invalid/app' + query);
	const page = {
		flowParams: null,
		location: { href: url.href, search: url.search },
		urlParameters: hostQuery,
		navigator: { userAgent: 'test', platform: 'Linux' }, matchMedia: () => ({ matches: false }),
		localStorage: { getItem: key => key === 'local-url-parameters' ? '{"book":"local","same":"stored"}' : null },
		console, process,
		require: name => name === 'nw.gui' ? { App: { argv } } : require(name),
	};
	page.window = page;
	page.global = page;
	vm.runInNewContext(fs.readFileSync(file, 'utf8'), page);
	return page;
}

test('browser direct and cached lookups agree and decoded names survive forwarding', () => {
	const file = compile('browser', [exportsArg, 'jslibraryobject=flowParams']);
	const page = loadPage(file, '?part%2Bnumber=a%2Bb=c&notes=line%091&same=old&same=&bare');
	const app = page.flowParams;
	assert.deepEqual([...app.readParameter('same')], ['', '']);
	assert.deepEqual([...app.readParameter('host')], ['embedded', 'embedded']);
	assert.deepEqual([...app.readParameter('book')], ['local', '']);
	assert.deepEqual([...app.readParameter('part+number')], ['a+b=c', 'a+b=c']);
	const serializer = require(compile('writer', ['nodejs=1', 'jslibrary=forward'], 'forward.flow'));
	assert.equal(serializer.forward([['a+b&c', 'x+y\t\r']]), '?a%2Bb%26c=x%2By%09%0D');
	const forwarded = loadPage(file, serializer.forward(app.parameterPairs())).flowParams;
	assert.deepEqual([...forwarded.readParameter('part+number')], ['a+b=c', 'a+b=c']);
	assert.deepEqual([...forwarded.readParameter('notes')], ['line\t1', 'line\t1']);
	app.changeCached('host', 'changed');
	assert.deepEqual([...app.readParameter('host')], ['changed', 'embedded']);
	page.location.search = '?host=earlier&%68ost&&=unnamed&&bad=A+%xx';
	assert.deepEqual([...app.readParameter('host')], ['changed', '']);
	assert.equal(app.readParameter('')[1], 'unnamed');
	assert.equal(app.readParameter('bad')[1], 'A+%xx');
	page.location.search = '';
	assert.deepEqual([...app.readParameter('host')], ['changed', 'embedded']);
	delete page.urlParameters;
	assert.deepEqual([...app.readParameter('host')], ['changed', '']);
	assert.equal(Object.hasOwn(Object.fromEntries(app.parameterPairs()), 'host'), false);
});

test('browser host query accepts an optional leading question mark and keeps field data', () => {
	const file = compile('browser', [exportsArg, 'jslibraryobject=flowParams']);
	for (const prefix of ['', '?']) {
		const source = prefix + 'section/topic=Are+you+ready?&name=host&ui:theme#ignored&name=fragment';
		const page = loadPage(file, '?name=', [], source);
		const app = page.flowParams;
		assert.deepEqual([...app.readParameter('section/topic')], ['Are you ready?', 'Are you ready?']);
		assert.deepEqual([...app.readParameter('name')], ['', '']);
		assert.deepEqual(Object.fromEntries(app.parameterPairs()), {'section/topic': 'Are you ready?', name: '', 'ui:theme': ''});
		page.location.search = '';
		assert.deepEqual([...app.readParameter('name')], ['', 'host']);
		page.urlParameters = 'name=A%2BB+C';
		assert.deepEqual([...app.readParameter('name')], ['', 'A+B C']);
		assert.equal(Object.fromEntries(app.parameterPairs()).name, 'A+B C');
	}
});

test('NW page query wins over literal startup arguments', () => {
	const file = compile('nw', ['nwjs=1', exportsArg, 'jslibraryobject=flowParams']);
	const app = loadPage(file, '?same=page', ['same=startup', 'other=+%20=b']).flowParams;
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
	const hidden = Object.create({tags: 'inherited'});
	Object.defineProperty(hidden, '__id__', {value: 'hidden'});
	const headers = {};
	handler({method: 'GET', query: hidden}, {set: (name, value) => { headers[name] = value; }});
	assert.deepEqual(headers, {'X-tags': '||0', 'X-__id__': '||0', 'X-hx__closures__': '||0'});
});
