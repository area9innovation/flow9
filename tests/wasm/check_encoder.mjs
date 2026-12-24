// From the repository root:
// bin/flowc1 tests/wasm/encoder.flow bytecode=encoder.bytecode
// bin/flowcpp --batch encoder.bytecode | node tests/wasm/check_encoder.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const values = JSON.parse(readFileSync(0, 'utf8'));
// Check the public [int] result before Uint8Array can truncate any values.
assert.ok(values.every(b => Number.isInteger(b) && b >= 0 && b <= 255));
const module = new WebAssembly.Module(Uint8Array.from(values));
assert.deepEqual(WebAssembly.Module.customSections(module, 'méta').map(b => [...new Uint8Array(b)]),
    [[1], [2], [3], [4], [5], [6]]);

const { memory, init, number, trap } = new WebAssembly.Instance(module).exports;
const bytes = new Uint8Array(memory.buffer, 0, 193);
const expected = new Uint8Array(bytes.length);
expected.set([65, 66, 67], 8);
expected.set([0, 255], 16);
assert.deepEqual(bytes, expected);
init();
expected.set(Array.from({ length: 128 }, (_, i) => i), 64);
assert.deepEqual(bytes, expected);
assert.equal(number(), -2.5);
assert.throws(trap, WebAssembly.RuntimeError);
console.log('WebAssembly encoder checks passed');
