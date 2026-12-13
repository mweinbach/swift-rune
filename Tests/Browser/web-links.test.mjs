import assert from 'node:assert/strict';
import test from 'node:test';
import {drainExternalLinks, openLink, resolveLink} from '../../Sources/Rune/Resources/Web/rune-web-links.mjs';

const encoder = new TextEncoder();
const decoder = new TextDecoder();
function page() {
    const calls = [];
    const activation = {isActive:true};
    const win = {
        navigator:{userActivation:activation},
        location:{origin:'https://notes.test',assign(url) { calls.push(['assign',url]); }},
        open(...args) { activation.isActive = false; calls.push(['open',...args]); return null; }
    };
    const doc = {baseURI:'https://notes.test/work/',defaultView:win,location:win.location};
    return {win,doc,calls};
}

test('new tabs do not receive an opener or referrer, and activation is sampled before it is consumed', () => {
    const {win,calls} = page();
    assert.equal(openLink('https://example.org/a',win),true);
    assert.equal(openLink('mailto:help@example.org',win),false);
    delete win.navigator.userActivation;
    assert.equal(openLink('https://example.org/b',win),true);
    assert.deepEqual(calls.map(([op,url,target,features]) => [op,target,features]),
        Array.from({length:3},()=>['open','_blank','noopener,noreferrer']));
    assert.throws(()=>openLink('javascript:alert(1)',win));
    assert.throws(()=>openLink('/relative',win));
});

test('only same-origin, same-tab links can be routed by the app', () => {
    const {doc} = page();
    assert.deepEqual(resolveLink('notes/4?e=1',doc),['https://notes.test/work/notes/4?e=1',true]);
    assert.deepEqual(resolveLink('https://notes.test:8443',doc),['https://notes.test:8443/',false]);
    assert.deepEqual(resolveLink('mailto:help@notes.test',doc),['mailto:help@notes.test',false]);
    assert.throws(()=>resolveLink('data:text/plain,test',doc));
});

test('WASI snapshots survive scratch reuse, callback IDs remain exact, and failed links report once', () => {
    const links = [
        {id:'0',sameTab:true,url:'./handled'},
        {id:'9007199254740999',sameTab:true,url:'./fallback'},
        {id:'2',sameTab:true,url:'https://example.org/'},
        {id:'3',sameTab:false,url:'https://example.org/a'},
        {id:'4',sameTab:false,url:'https://example.org/b'},
        {id:'5',sameTab:false,url:'file:///forbidden'}
    ];
    const {doc,calls} = page();
    const memory = new WebAssembly.Memory({initial:1});
    const packet = encoder.encode(JSON.stringify(links));
    new Uint8Array(memory.buffer).set(packet);
    const reports = [], routed = [];
    const wasm = {
        memory,
        rune_web_buffer() { return 0; },
        rune_web_links() { return packet.length; },
        rune_web_link_route(size) {
            const url = decoder.decode(new Uint8Array(memory.buffer,0,size));
            memory.grow(1);
            routed.push(url);
            return Number(url.endsWith('/handled'));
        },
        rune_web_link_result(id,status) { reports.push([id,status]); }
    };
    assert.equal(drainExternalLinks(wasm,doc,encoder,decoder),true);
    assert.deepEqual(routed,['https://notes.test/work/handled','https://notes.test/work/fallback']);
    assert.deepEqual(calls.slice(0,2),[['assign','https://notes.test/work/fallback'],['assign','https://example.org/']]);
    assert.deepEqual(reports,[[9007199254740999n,0],[2n,0],[3n,0],[4n,1],[5n,2]]);
    assert.equal(drainExternalLinks({},doc,encoder,decoder),false);
});
