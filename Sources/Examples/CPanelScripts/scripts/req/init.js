const row = require('@self/views/row');
let escaped = false;
try { require('../outside'); escaped = true; } catch (_) {}
module.exports = { probe() { return row + '|' + escaped; } };
