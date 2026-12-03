import assert from 'node:assert/strict';
import test from 'node:test';
import {
    formatFsaTypes,
    formatPickerAccept,
    parsePickerFilterEntry,
    pickerAriaLabel,
    pickerRequests,
} from '../../Sources/Rune/Resources/Web/rune-web-file-picker.mjs';

// Mirrors upstream bridge.test.mjs "openFilePicker forwards MIME patterns to accept and FSA
// types and gives <input type="file"> an aria-label" (658d9af5b).

test('MIME-only filter passes the pattern through to accept and labels the input from the title', () => {
    const imageMime = [{ name: 'Images', extensions: ['image/*'] }];
    assert.equal(formatPickerAccept(imageMime), 'image/*');
    assert.equal(pickerAriaLabel('Pick an image', false), 'Pick an image');
});

test('mixed MIME patterns and extensions normalize case, deduplicate and reject malformed slashes', () => {
    const mixed = [
        { name: 'Images', extensions: ['IMAGE/*', 'image/*', 'png', '.jpg', '*.webp', 'image/svg+xml'] },
        { name: 'Docs', extensions: ['application/pdf', 'image/', '/png', 'a/b/c', 'text/plain; charset=utf-8', '*', '*/*'] },
    ];
    assert.equal(formatPickerAccept(mixed), 'image/*,.png,.jpg,.webp,image/svg+xml,application/pdf');
    assert.equal(pickerAriaLabel('   ', false), 'Choose file', 'whitespace title falls back to singular default');
});

test('wildcard-only filters omit accept and a multi-select empty title uses the plural default', () => {
    const invalidOnly = [{ name: 'Bad', extensions: ['*', '*.*', '*/*', 'image/', '/png'] }];
    assert.equal(formatPickerAccept(invalidOnly), '');
    assert.equal(pickerAriaLabel('', true), 'Choose files');
    assert.deepEqual(formatFsaTypes(invalidOnly), []);
});

test('save picker types map MIME patterns into accept keys without prefixing dots', () => {
    assert.deepEqual(formatFsaTypes([{ name: 'Images', extensions: ['image/*'] }]), [
        { description: 'Images', accept: { 'image/*': [] } },
    ]);
    const mixedSave = [
        { name: 'Images', extensions: ['image/*', 'png', '.jpg'] },
        { name: 'Photos', extensions: ['IMAGE/PNG', 'image/jpeg', 'png'] },
        { name: 'JSON', extensions: ['json'] },
        { name: '', extensions: ['application/pdf'] },
    ];
    assert.deepEqual(formatFsaTypes(mixedSave), [
        { description: 'Images', accept: { 'image/*': ['.png', '.jpg'] } },
        { description: 'Photos', accept: { 'image/png': ['.png'], 'image/jpeg': [] } },
        { description: 'JSON', accept: { 'application/octet-stream': ['.json'] } },
        { description: 'application/pdf', accept: { 'application/pdf': [] } },
    ]);
});

test('entries classify as mime, ext or nothing', () => {
    assert.deepEqual(parsePickerFilterEntry(' Image/PNG '), { kind: 'mime', value: 'image/png' });
    assert.deepEqual(parsePickerFilterEntry('*.tar.gz'), { kind: 'ext', value: '.tar.gz' });
    assert.equal(parsePickerFilterEntry(null), null);
    assert.equal(parsePickerFilterEntry('*.*'), null);
});

test('the host payload is an array of requests; a lone object still works', () => {
    assert.deepEqual(pickerRequests([{ id: 1 }, null, { id: 2 }]), [{ id: 1 }, { id: 2 }]);
    assert.deepEqual(pickerRequests({ id: 3 }), [{ id: 3 }]);
    assert.deepEqual(pickerRequests(null), []);
});
