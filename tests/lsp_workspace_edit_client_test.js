'use strict';

// Unzip resources/vscode/flow.vsix into $client, compile lsp_workspace_edit_test.flow, then run:
// flowcpp --batch "$bytecode" -- client-fixtures=1 | node tests/lsp_workspace_edit_client_test.js "$client"
const assert = require('node:assert/strict');
const fs = require('node:fs');
const Module = require('node:module');
const path = require('node:path');

// The extension host records effects; the shipped converter decides which edits to apply.
class WorkspaceEdit {
    constructor() { this.operations = []; }
    set(uri, edits) { for (const edit of edits) this.replace(uri, edit.range, edit.newText); }
    replace(uri, range, text) { this.operations.push(['replace', uri, range, text]); }
    createFile(uri, options) { this.operations.push(['create', uri, options]); }
    renameFile(from, to, options) { this.operations.push(['rename', from, to, options]); }
    deleteFile(uri, options) { this.operations.push(['delete', uri, options]); }
}
class TextEdit {
    constructor(range, newText) { this.range = range; this.newText = newText; }
}
class Range {
    constructor(startLine, startCharacter, endLine, endCharacter) {
        this.start = { line: startLine, character: startCharacter };
        this.end = { line: endLine, character: endCharacter };
    }
}

async function main() {
    const vscode = new Proxy({ WorkspaceEdit, TextEdit, Range }, {
        get: (target, key) => target[key] ?? class {}, // unused VS Code base classes at module load
    });
    const load = Module._load;
    Module._load = function (name, ...rest) {
        return name === 'vscode' ? vscode : load.call(this, name, ...rest);
    };
    const file = path.resolve(process.argv[2], 'extension/node_modules/vscode-languageclient/lib/common/protocolConverter.js');
    const converter = require(file).createConverter(uri => uri);
    Module._load = load;

    let plainInsertion = false;
    const prefix = 'workspace-fixture ';
    for (const line of fs.readFileSync(0, 'utf8').split(/\r?\n/)) {
        if (!line.startsWith(prefix)) continue;
        const [original, encoded] = JSON.parse(line.slice(prefix.length));
        const before = await converter.asWorkspaceEdit(original);
        const after = await converter.asWorkspaceEdit(encoded);
        assert.deepEqual(after.operations, before.operations, JSON.stringify(original));
        if (original.changes && !original.documentChanges && before.operations.some(op => op[0] === 'replace' && op[3] === 'hello')) {
            plainInsertion = true;
        }
    }
    assert.ok(plainInsertion, 'expected a non-empty changes-only insertion from the Flow fixture');
    console.log('Bundled workspace edit converter tests passed');
}

main().catch(err => { console.error(err); process.exitCode = 1; });
