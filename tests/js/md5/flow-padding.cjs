// flowc1 lib/math/md5.flow es6=md5-lib.js nodejs=1 jslibrary=md5BlockCount,md5Block,md5binary
// node tests/js/md5/flow-padding.cjs ./md5-lib.js
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { md5BlockCount, md5Block, md5binary } = require(require('node:path').resolve(process.argv[2]));

for (const length of [0, 1, 55, 56, 63, 64, 119, 120]) {
    const bytes = Buffer.alloc(length, 0xa5);
    assert.equal(md5binary(bytes.toString('latin1')), createHash('md5').update(bytes).digest('hex'));
}

for (const length of [2 ** 29 - 1, 2 ** 29, 2 ** 29 + 1, 2 ** 31 - 8, 2 ** 31 - 1]) {
    const blocks = md5BlockCount(length);
    assert.equal(blocks, Math.ceil((length + 9) / 64), `block count at ${length}`);
    // Virtual input: a byte exists only when the Flow implementation reads it.
    const bytes = new Proxy({ length }, {
        get(target, key) {
            if (key === 'length') return target.length;
            assert.ok(Number(key) >= 0 && Number(key) < length, `byte ${key} outside input`);
            return 0xa5;
        },
    });
    for (let block = Math.floor(length / 64); block < blocks; block++) {
        const tail = Buffer.alloc(64);
        const remaining = length - block * 64;
        if (remaining >= 0) {
            tail.fill(0xa5, 0, remaining);
            tail[remaining] = 0x80;
        }
        if (block === blocks - 1) tail.writeBigUInt64LE(BigInt(length) * 8n, 56);
        const words = Array.from({ length: 16 }, (_, i) => tail.readInt32LE(i * 4));
        assert.deepEqual(md5Block(bytes, block, blocks), words, `block ${block} at ${length}`);
    }
}
