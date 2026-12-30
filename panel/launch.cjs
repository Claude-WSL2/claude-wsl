const path = require('node:path');
const preferences = require('../modules/launch/panel/launch.cjs');
const file = root => path.join(root, 'runtime', 'launch.json');

function read(root, env, options) {
  return preferences.read(file(root), env, options);
}

function save(root, value) {
  return preferences.save(file(root), value);
}

module.exports = { read, save };
if (require.main === module) {
  // Diagnostic output is deliberately limited to the same non-secret fields as the panel.
  try { console.log(JSON.stringify(read(path.resolve(__dirname, '..'), process.env, process.argv[2]))); }
  catch { console.error('Invalid launch option.'); process.exitCode = 1; }
}
