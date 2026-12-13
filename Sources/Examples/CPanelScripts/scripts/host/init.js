const host = require('@app/host');
const seen = {};
host.changed.Connect((v) => { seen.signal = v; });
module.exports = { async start() { seen.async = await host.double(21); }, seen() { return seen; } };
