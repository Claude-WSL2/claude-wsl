// Compatibility entry. The launcher runs this path once a day, next to the private files in runtime/proxy.
const path = require('node:path');
module.exports = require('../modules/subscriptions/windows/subscription.cjs');
if (require.main === module) module.exports.runDaily(path.join(__dirname, 'proxy'));
