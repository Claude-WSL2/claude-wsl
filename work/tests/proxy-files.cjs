// Copies the scripts that read subscriptions and write the proxy configuration into a temporary installation.
const fs = require('node:fs');
const path = require('node:path');
const project = path.join(__dirname, '../..');

module.exports = root => {
  for (const name of ['runtime/prepare-proxy.cjs', 'runtime/subscription.cjs', 'modules/subscriptions/windows', 'modules/proxy/windows'])
    fs.cpSync(path.join(project, name), path.join(root, name), { recursive: true });
};
