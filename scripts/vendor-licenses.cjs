// Read license texts from the same package releases as the browser bundles.
const { execFileSync } = require('node:child_process');
const { readFileSync, readdirSync } = require('node:fs');
const { join } = require('node:path');

const dir = process.argv[2];
const read = (file, member) => execFileSync('tar', ['-xOf', join(dir, file), `package/${member}`], {
  encoding: 'utf8', maxBuffer: 64 * 1024 * 1024,
});
const docs = /^(?:licen[cs]e|copying|notice|third[_-]party[_-]notices|authors)(?:[-_][\w-]+)?(?:\.(?:txt|md|markdown))?$/i;
const archives = new Map(readdirSync(dir).filter(file => file.endsWith('.tgz')).map(file => {
  const { name, version } = JSON.parse(read(file, 'package.json'));
  const files = execFileSync('tar', ['-tf', join(dir, file)], { encoding: 'utf8' })
    .split('\n').filter(path => path.startsWith('package/')).map(path => path.slice(8));
  return [`${name}@${version}`, { file, files }];
}));
const bundle = (name, map) => {
  const lines = readFileSync(join(dir, 'VERSIONS'), 'utf8').split('\n');
  const version = lines.find(line => line.startsWith(`${name} `)).split(' ')[1];
  return [version, JSON.parse(read(archives.get(`${name}@${version}`).file, map)).sources];
};

async function get(url) {
  const response = await fetch(url);
  if (!response.ok) throw Error(`${url}: HTTP ${response.status}`);
  return response.text();
}

const raw = 'https://raw.githubusercontent.com/';
const note = (label, text) => {
  if (!text.trim()) throw Error(`Empty notice for ${label}`);
  process.stdout.write(`\n==== ${label} ====\n\n${text.trimEnd()}\n`);
};

async function main() {
  const [version, markdownSources] = bundle('markdown-it', 'dist/browser/markdown-it.umd.min.js.map');
  const lock = JSON.parse(await get(`${raw}markdown-it/markdown-it/${version}/package-lock.json`));
  if (lock.version !== version) throw Error('markdown-it source lockfile does not match the bundle');
  const refs = new Set(archives.keys());
  for (const source of markdownSources) {
    const m = source.match(/\/(node_modules\/(?:@[^/]+\/)?[^/]+)\//);
    if (!source.includes('/node_modules/')) continue;
    const pkg = m && lock.packages[m[1]];
    if (!pkg?.version) throw Error(`Cannot identify bundled source: ${source}`);
    refs.add(`${m[1].slice(13)}@${pkg.version}`);
  }

  const [mermaid, mermaidSources] = bundle('mermaid', 'dist/mermaid.min.js.map');
  for (const source of mermaidSources) {
    if (!source.includes('/node_modules/')) continue;
    const m = source.match(/\/\.pnpm\/((?:@[^+/]+\+)?[^@/]+)@([^_/()]+)[^/]*\/node_modules\//);
    if (!m) throw Error(`Cannot identify bundled source: ${source}`);
    refs.add(`${m[1].replace('+', '/')}@${m[2]}`);
  }
  // The parser and ELK are themselves built bundles, not expanded in Mermaid's map.
  if (mermaid !== '12.4.1' || !refs.has('elkjs@0.12.0')) {
    throw Error('Review the nested Mermaid parser packages and ELK-SOURCE.md for this release');
  }
  for (const ref of [
    '@mermaid-js/parser@2.0.1', '@chevrotain/types@13.2.0', 'langium@4.4.0', 'chevrotain-allstar@0.5.0',
    'vscode-languageserver@10.1.1', 'vscode-languageserver-protocol@3.18.3', 'vscode-languageserver-protocol@3.18.4',
    'vscode-jsonrpc@9.0.2', 'vscode-jsonrpc@9.0.3', 'vscode-languageserver-textdocument@1.0.15',
    'vscode-languageserver-types@3.18.3', 'vscode-languageserver-types@3.18.4', 'vscode-uri@3.1.0', 'web-worker@1.4.1',
  ]) refs.add(ref);

  const pending = [...refs].sort().filter(ref => !archives.has(ref));
  const packed = JSON.parse(execFileSync('npm', ['pack', '--ignore-scripts', '--json', ...pending], {
    cwd: dir, encoding: 'utf8', maxBuffer: 32 * 1024 * 1024,
  }));
  for (const pkg of packed) archives.set(pkg.id, { file: pkg.filename, files: pkg.files.map(f => f.path) });

  process.stdout.write('Third-party licenses for markdown-browser.nvim\n\nSee ELK-SOURCE.md for corresponding source and OCTICONS-LICENSE for the SVG icons.\n');
  for (const ref of [...refs].sort()) {
    const { file, files } = archives.get(ref);
    const notices = files.filter(path => docs.test(path)).sort();
    if (ref === 'fastdom@1.0.12' && notices.length === 0) {
      const license = read(file, 'README.md').split(/^## License[ \t]*\r?\n/m)[1]?.split(/^## /m)[0];
      if (!license) throw Error(`Missing license for ${ref}`);
      note(`${ref} / README.md (License)`, license.trim());
    } else {
      if (!notices.length) throw Error(`Missing license for ${ref}`);
      for (const path of notices) note(`${ref} / ${path}`, read(file, path));
    }
  }

  for (const [label, url] of [
    ['Eclipse Layout Kernel 0.12.0 notices', `${raw}eclipse-elk/elk/323312916048544e4e594eab3303cdb0d01e2929/NOTICE.md`],
    ['Eclipse Layout Kernel 0.12.0 dependency notices', `${raw}eclipse-elk/elk/323312916048544e4e594eab3303cdb0d01e2929/DEPENDENCIES`],
    ['GWT 2.11.0', `${raw}gwtproject/gwt/2.11.0/user/src/com/google/gwt/core/COPYING`],
    ['Guava 31.1-jre', `${raw}google/guava/v31.1/COPYING`],
    ['EMF-GWT 2.12.4 (copyright Ed Merks and others; see source)', `${raw}spdx/license-list-data/v3.26.0/text/EPL-1.0.txt`],
    ['Eclipse Xtext and Xtend 2.36.0 license', `${raw}eclipse-xtext/xtext/v2.36.0/LICENSE`],
    ['Eclipse Xtext and Xtend 2.36.0 notices', `${raw}eclipse-xtext/xtext/v2.36.0/NOTICE.md`],
    ['Primer CSS (Markdown styling)', `${raw}primer/css/502fea95cdc38370270eb7c84adae85a3dda1d23/LICENSE`],
    ['github-markdown-css (Markdown styling)', `${raw}sindresorhus/github-markdown-css/7f38dcb9054bc5d860fac65291f5c98fef47932c/license`],
  ]) note(label, await get(url));
}

main().catch(error => { console.error(error.message); process.exitCode = 1; });
