import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// Replay the Java request locally through Fetch's multipart parser.
const [contentType, name, hex] = process.argv.slice(2);
const request = new Request('http://localhost/', {
    method: 'POST', headers: { 'Content-Type': contentType }, body: readFileSync(0)
});
const form = await request.formData();
assert.equal(form.get('notes+%5B1%5D'), 'a%2Bb+%26+c');
const file = form.get('binaryFile');
assert.equal(file.name, name);
assert.deepEqual(Buffer.from(await file.arrayBuffer()), Buffer.from(hex, 'hex'));
