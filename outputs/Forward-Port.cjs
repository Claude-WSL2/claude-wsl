const { forward, run } = require('../modules/forward/windows/Forward-Port.cjs');

module.exports = { forward };
if (require.main === module) run();
