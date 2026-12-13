import assert from 'node:assert/strict';
import test from 'node:test';
import { presentWebShare } from '../../Sources/Rune/Resources/Web/rune-web-share.mjs';

const request = {id: '42', title: 'Notes', url: 'https://example.org/notes/42', text: null, files: []};
const answer = {kind: 'shareReply', id: '42'};

test('invokes the browser during user activation and replies asynchronously', async () => {
    let active = true;
    let called = 0;
    const replies = [];
    const navigator = {share(data) {
        assert.equal(this, navigator);
        assert(active);
        ++called;
        assert.deepEqual(data, {title: request.title, url: request.url});
    }};
    presentWebShare(request, navigator, value => replies.push(value));
    active = false;
    assert.equal(called, 1);
    assert.deepEqual(replies, []);
    await Promise.resolve();
    assert.deepEqual(replies, [{...answer, service: 'navigator.share'}]);
});

test('no file paths or unsupported data reach navigator.share', async () => {
    const replies = [];
    const send = value => replies.push(value);
    presentWebShare({...request, files: ['/home/user/private.txt']}, {share: assert.fail}, send);
    presentWebShare(request, {}, send);
    assert.equal(replies.length, 0);
    await Promise.resolve();
    assert.deepEqual(replies, [
        {...answer, unsupported: "the web can't share a file by its path"},
        {...answer, unsupported: 'this browser has no navigator.share'},
    ]);
});

test('dismissal, failure and thrown exceptions stay distinct', async () => {
    const responses = [
        [() => Promise.reject({name: 'AbortError'}), {cancel: true}],
        [() => Promise.reject({name: 'NotAllowedError', message: 'Denied'}), {error: 'Denied'}],
        [() => { throw {name: 'NotAllowedError'}; }, {error: 'NotAllowedError'}],
    ];
    for (const [share, expected] of responses) {
        const result = await new Promise(resolve => presentWebShare(request, {share}, resolve));
        assert.deepEqual(result, {...answer, ...expected});
    }
});
