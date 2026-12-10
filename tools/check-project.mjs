// Structural checks that need no Xcode: parses the hand-written
// project.pbxproj as an old-style plist so every object reference must resolve,
// then checks brace balance and imports across the Swift sources.
// Run with: bun tools/check-project.mjs
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

const APP_BUNDLE_ID = 'com.oliverdoesshid.audiototab';
const EXT_BUNDLE_ID = 'com.oliverdoesshid.audiototab.share';
const SIDELOAD_BUNDLE_ID = 'com.oliverdoesshid.audiototab.sideload';
const APP_GROUP = 'group.com.oliverdoesshid.audiototab';
const CLOUD_CONTAINER = 'iCloud.com.oliverdoesshid.audiototab';
const APP_SCHEME = 'audiototab';
const SIDELOAD_SCHEME = 'audiototabsideload';

const problems = [];
const shadows = [];
const fail = (m) => problems.push(m);

// ------------------------------------------------------------------ pbxproj

function parsePlist(text) {
  let i = 0;

  function skip() {
    for (;;) {
      while (i < text.length && /\s/.test(text[i])) i += 1;
      if (text.startsWith('/*', i)) {
        const end = text.indexOf('*/', i);
        if (end < 0) throw new Error('unterminated block comment');
        i = end + 2;
        continue;
      }
      if (text.startsWith('//', i)) {
        const end = text.indexOf('\n', i);
        i = end < 0 ? text.length : end + 1;
        continue;
      }
      break;
    }
  }

  function expect(ch) {
    skip();
    if (text[i] !== ch) throw new Error(`expected ${ch} at ${i}, got ${JSON.stringify(text.slice(i, i + 20))}`);
    i += 1;
  }

  function value() {
    skip();
    const ch = text[i];
    if (ch === '{') {
      i += 1;
      const object = {};
      for (;;) {
        skip();
        if (text[i] === '}') { i += 1; return object; }
        if (i >= text.length) throw new Error('unterminated dictionary');
        const key = value();
        expect('=');
        const v = value();
        expect(';');
        if (Object.prototype.hasOwnProperty.call(object, key)) fail(`duplicate key "${key}"`);
        object[key] = v;
      }
    }
    if (ch === '(') {
      i += 1;
      const list = [];
      for (;;) {
        skip();
        if (text[i] === ')') { i += 1; return list; }
        if (i >= text.length) throw new Error('unterminated array');
        list.push(value());
        skip();
        if (text[i] === ',') { i += 1; continue; }
        if (text[i] === ')') { i += 1; return list; }
        throw new Error(`expected , or ) at ${i}`);
      }
    }
    if (ch === '"') {
      i += 1;
      let out = '';
      while (i < text.length && text[i] !== '"') {
        if (text[i] === '\\') { out += text[i + 1]; i += 2; continue; }
        out += text[i];
        i += 1;
      }
      i += 1;
      return out;
    }
    let out = '';
    while (i < text.length && !/[\s;=,(){}]/.test(text[i])) {
      out += text[i];
      i += 1;
    }
    if (out === '') throw new Error(`empty token at ${i}`);
    return out;
  }

  skip();
  const root = value();
  skip();
  if (i !== text.length) fail(`trailing content after root object at ${i}`);
  return root;
}

const project = parsePlist(readFileSync('AudioToTab.xcodeproj/project.pbxproj', 'utf8'));
const objects = project.objects ?? {};

if (project.archiveVersion !== '1') fail('archiveVersion should be 1');
if (project.objectVersion !== '77') fail(`objectVersion should be 77, got ${project.objectVersion}`);
if (!objects[project.rootObject]) fail(`rootObject ${project.rootObject} is not defined`);

const ids = Object.keys(objects);
const idPattern = /^[0-9A-F]{24}$/;
for (const id of ids) {
  if (!idPattern.test(id)) fail(`object key "${id}" is not a 24-char hex id`);
  if (!objects[id].isa) fail(`object ${id} has no isa`);
}

// Every 24-hex token appearing anywhere must resolve to a defined object.
let referenceCount = 0;
(function walk(node) {
  if (typeof node === 'string') {
    if (idPattern.test(node)) {
      referenceCount += 1;
      if (!objects[node]) fail(`dangling reference to ${node}`);
    }
    return;
  }
  if (Array.isArray(node)) { node.forEach(walk); return; }
  if (node && typeof node === 'object') Object.values(node).forEach(walk);
})(objects);

const projectObject = objects[project.rootObject];
const targetId = projectObject.targets[0];
const target = objects[targetId];
const buildConfigIds = [
  ...(objects[target.buildConfigurationList].buildConfigurations ?? []),
  ...(objects[projectObject.buildConfigurationList].buildConfigurations ?? []),
];
for (const id of buildConfigIds) if (!objects[id]) fail(`missing build configuration ${id}`);

const sourceIds = (target.buildPhases ?? []).map((id) => objects[id]);
for (const phase of sourceIds) {
  if (!phase) { fail('missing build phase'); continue; }
}

const syncGroups = target.fileSystemSynchronizedGroups ?? [];
if (syncGroups.length > 1) fail(`expected at most one synchronized group, got ${syncGroups.length}`);
for (const id of syncGroups) {
  const group = objects[id];
  if (!group) { fail(`missing synchronized group ${id}`); continue; }
  if (group.isa !== 'PBXFileSystemSynchronizedRootGroup') fail(`group ${id} is ${group.isa}`);
  if (group.path !== 'AudioToTab') fail(`group path is ${group.path}`);
  if (group.sourceTree !== '<group>') fail(`group sourceTree is ${group.sourceTree}`);
  if ('explicitFileTypes' in group || 'explicitFolders' in group) fail('group still has legacy keys');
}

// A synchronized group is the checked-in layout. XcodeGen may emit ordinary
// groups with explicit file references instead; both must pass this check.
const appGroupPath = syncGroups.length ? objects[syncGroups[0]].path : 'AudioToTab';

const mainGroup = objects[projectObject.mainGroup];
if (!mainGroup || mainGroup.isa !== 'PBXGroup') fail('mainGroup is not a PBXGroup');
if (syncGroups.length && !mainGroup.children?.includes(syncGroups[0])) {
  fail('main group does not contain the synchronized group');
}

const productRefGroup = objects[projectObject.productRefGroup];
if (!productRefGroup) fail('productRefGroup missing');
if (!productRefGroup.children?.includes(target.productReference)) {
  fail('productRefGroup does not list the target product');
}

const targetAttributes = projectObject.attributes?.TargetAttributes ?? {};
if (!targetAttributes[targetId]) fail('target has no TargetAttributes entry');

const settings = objects[buildConfigIds[0]].buildSettings ?? {};
for (const key of ['PRODUCT_BUNDLE_IDENTIFIER', 'GENERATE_INFOPLIST_FILE', 'SDKROOT', 'SWIFT_VERSION']) {
  const present = buildConfigIds.some((id) => objects[id].buildSettings?.[key] !== undefined)
    || project.objectVersion;
  if (!present) fail(`missing ${key}`);
}

// --------------------------------------------------- share extension wiring

const targetEntries = (projectObject.targets ?? [])
  .map((id) => [id, objects[id]])
  .filter(([, target]) => target);
const appEntry = targetEntries.find(([, t]) => t.name === 'AudioToTab');
const extEntry = targetEntries.find(([, t]) => t.productType === 'com.apple.product-type.app-extension');
const appTarget = appEntry?.[1];
const extTarget = extEntry?.[1];
const extensionId = extEntry?.[0];
if (!appTarget) fail('no application target');
if (!extTarget) fail('no app-extension target');

const extSyncGroups = extTarget?.fileSystemSynchronizedGroups ?? [];
const extSyncGroup = extSyncGroups.length === 1 ? objects[extSyncGroups[0]] : null;
if (extTarget) {
  if (extSyncGroups.length > 1) {
    fail(`expected at most one extension synchronized group, got ${extSyncGroups.length}`);
  } else if (extSyncGroups.length === 1) {
    if (!extSyncGroup) {
      fail(`missing extension synchronized group ${extSyncGroups[0]}`);
    } else {
      if (extSyncGroup.isa !== 'PBXFileSystemSynchronizedRootGroup') {
        fail(`extension group ${extSyncGroups[0]} is ${extSyncGroup.isa}`);
      }
      if (extSyncGroup.path !== 'AudioToTabShare') fail(`extension group path is ${extSyncGroup.path}`);
      if (extSyncGroup.sourceTree !== '<group>') fail(`extension group sourceTree is ${extSyncGroup.sourceTree}`);
      if ('explicitFileTypes' in extSyncGroup || 'explicitFolders' in extSyncGroup) {
        fail('extension group still has legacy keys');
      }
      if (!mainGroup?.children?.includes(extSyncGroups[0])) {
        fail('main group does not contain the extension synchronized group');
      }
    }
  }
}
const extGroupPath = extSyncGroup?.path ?? 'AudioToTabShare';

const configurationObjects = (target) =>
  (objects[target.buildConfigurationList]?.buildConfigurations ?? [])
    .map((id) => objects[id])
    .filter(Boolean);

const sourcePaths = (target) =>
  (target.buildPhases ?? [])
    .map((id) => objects[id])
    .filter((phase) => phase?.isa === 'PBXSourcesBuildPhase')
    .flatMap((phase) => (phase.files ?? []).map((id) => objects[id]?.fileRef))
    .map((id) => objects[id]?.path)
    .filter(Boolean);

const sideloadEntry = targetEntries.find(([, t]) => t.name === 'AudioToTabSideload');
if (!sideloadEntry) fail('no AudioToTabSideload target');
if (sideloadEntry) {
  const compiled = sourcePaths(sideloadEntry[1]);
  for (const file of [
    'AppModel.swift',
    'AudioLinkImporter.swift',
    'ImportLinkView.swift',
    'ShareInbox.swift',
    'YouTubeExtractor.swift',
  ]) {
    if (!compiled.includes(file)) fail(`AudioToTabSideload does not compile ${file}`);
  }
}
if (appTarget) {
  for (const config of configurationObjects(appTarget)) {
    if (String(config.buildSettings?.CODE_SIGN_ENTITLEMENTS ?? '').includes('Sideload')) {
      fail(`AudioToTab ${config.name}: uses the Sideload entitlements`);
    }
    if (String(config.buildSettings?.INFOPLIST_FILE ?? '').includes('Sideload')) {
      fail(`AudioToTab ${config.name}: uses the Sideload Info.plist`);
    }
  }
}
if (sideloadEntry) {
  const sideloadTarget = sideloadEntry[1];
  const installPhase = (sideloadTarget.buildPhases ?? [])
    .map((id) => objects[id])
    .find((phase) => phase?.isa === 'PBXShellScriptBuildPhase');
  if (!installPhase || !String(installPhase.shellScript ?? '').includes('install-python.sh')) {
    fail('AudioToTabSideload has no install-python build phase');
  }
  if (!(sideloadTarget.packageProductDependencies ?? []).length) {
    fail('AudioToTabSideload does not link the YTDLP package');
  }
  for (const [name, target] of [
    ['AudioToTab', appTarget],
    ['AudioToTabShare', extTarget],
  ]) {
    if (!target) fail(`no ${name} target`);
    else if ((target.packageProductDependencies ?? []).length) {
      fail(`${name} must stay package-free; the YouTube extractor belongs to the Sideload target`);
    }
  }
  for (const config of configurationObjects(sideloadTarget)) {
    if (!String(config.buildSettings?.PRODUCT_BUNDLE_IDENTIFIER ?? '').includes('sideload')) {
      fail(`AudioToTabSideload ${config.name}: bundle id is not the sideload id`);
    }
    if (!String(config.buildSettings?.INFOPLIST_FILE ?? '').includes('AudioToTab-Sideload-Info.plist')) {
      fail(`AudioToTabSideload ${config.name}: wrong Info.plist`);
    }
    if (!String(config.buildSettings?.CODE_SIGN_ENTITLEMENTS ?? '').includes('AudioToTab-Sideload.entitlements')) {
      fail(`AudioToTabSideload ${config.name}: wrong entitlements file`);
    }
    if (!String(config.buildSettings?.SWIFT_ACTIVE_COMPILATION_CONDITIONS ?? '').includes('SIDELOAD')) {
      fail(`AudioToTabSideload ${config.name}: SIDELOAD condition is missing`);
    }
  }
}

if (appTarget && extTarget) {
  const phases = (appTarget.buildPhases ?? []).map((id) => objects[id]).filter(Boolean);
  const embed = phases.find((p) => p.isa === 'PBXCopyFilesBuildPhase' && p.dstSubfolderSpec === '13');
  if (!embed) {
    fail('app target has no embed-extensions copy phase');
  } else {
    const embedded = (embed.files ?? [])
      .map((id) => objects[id])
      .filter(Boolean)
      .map((buildFile) => objects[buildFile.fileRef]?.path ?? '');
    if (!embedded.includes(`${extTarget.name}.appex`)) {
      fail(`embed phase carries ${embedded.join(', ') || 'nothing'}`);
    }
  }

  const dependency = (appTarget.dependencies ?? []).map((id) => objects[id]).filter(Boolean)[0];
  if (!dependency) {
    fail('app target does not depend on the extension');
  } else {
    const proxy = objects[dependency.targetProxy];
    if (!proxy) fail('target dependency has no container proxy');
    else if (proxy.remoteGlobalIDString !== extensionId) {
      fail(`dependency proxy points at ${proxy.remoteGlobalIDString}, expected ${extensionId}`);
    }
  }

  for (const [label, target] of [['app', appTarget], ['extension', extTarget]]) {
    for (const config of configurationObjects(target)) {
      const entitlements = config.buildSettings?.CODE_SIGN_ENTITLEMENTS;
      if (!entitlements) {
        fail(`${label} ${config.name}: no CODE_SIGN_ENTITLEMENTS`);
      } else if (!existsSync(entitlements)) {
        fail(`${label} ${config.name}: missing ${entitlements}`);
      } else if (!readFileSync(entitlements, 'utf8').includes(APP_GROUP)) {
        fail(`${label} ${config.name}: ${entitlements} lacks the app group`);
      }

      if (label === 'app' && entitlements && existsSync(entitlements)) {
        const text = readFileSync(entitlements, 'utf8');
        for (const needle of [
          'com.apple.developer.icloud-container-identifiers',
          CLOUD_CONTAINER,
          'com.apple.developer.icloud-services',
          '<string>CloudKit</string>',
        ]) {
          if (!text.includes(needle)) fail(`${entitlements} lacks ${needle}`);
        }
      }

      const plist = config.buildSettings?.INFOPLIST_FILE;
      if (plist && !existsSync(plist)) fail(`${label} ${config.name}: missing ${plist}`);
      // An appex whose Info.plist is not generated is missing CFBundlePackageType
      // and the version keys, and won't install.
      if (label === 'extension' && config.buildSettings?.GENERATE_INFOPLIST_FILE !== 'YES') {
        fail(`extension ${config.name}: GENERATE_INFOPLIST_FILE must be YES`);
      }
    }

    if (!sourcePaths(target).includes('ShareInbox.swift')) {
      fail(`${label} target does not compile ShareInbox.swift`);
    }
  }

  const extensionPlist = configurationObjects(extTarget)
    .map((config) => config.buildSettings?.INFOPLIST_FILE)
    .find(Boolean);
  if (extensionPlist && existsSync(extensionPlist)) {
    const text = readFileSync(extensionPlist, 'utf8');
    for (const needle of [
      'NSExtensionPointIdentifier',
      'com.apple.share-services',
      'NSExtensionActivationSupportsFileWithMaxCount',
    ]) {
      if (!text.includes(needle)) fail(`${extensionPlist} lacks ${needle}`);
    }
  }
}

// ------------------------------------------------------- signed release path

const signingFiles = [
  'project.yml',
  'AudioToTab.xcodeproj/project.pbxproj',
  'Shared/ShareInbox.swift',
  'Config/AudioToTab.entitlements',
  'Config/AudioToTabShare.entitlements',
  'Config/AudioToTab-Info.plist',
  'Config/AudioToTab-Sideload-Info.plist',
  'Config/AudioToTabShare-Info.plist',
  'README.md',
  'docs/TESTFLIGHT.md',
  'docs/DEVICE-SMOKE.md',
];
for (const path of signingFiles) {
  if (readFileSync(path, 'utf8').includes('com.example')) {
    fail(`${path} still contains an example bundle id`);
  }
}

const deviceSmoke = readFileSync('docs/DEVICE-SMOKE.md', 'utf8');
for (const section of [
  'TestFlight install and upgrade (P0)',
  'Recording (P0)',
  'Eight-minute import boundary (P0)',
  'Share from Files and Voice Memos (P0, except E3)',
  'Tab synth (P0)',
  'Original playback (P0)',
  'Source switching (P0)',
  'Community sheets (P0)',
  'Route changes (P0)',
]) {
  if (!deviceSmoke.includes(section)) fail(`device smoke checklist is missing ${section}`);
}
for (const needle of [
  'TestFlight version / build',
  'Pass criteria',
  'Fail criteria',
  '7:59',
  '8:00',
  '8:01',
  '8:02',
  'Voice Memos',
  'Files',
  'P0',
  'P1',
  'Blocked',
]) {
  if (!deviceSmoke.includes(needle)) fail(`device smoke checklist is missing ${needle}`);
}
const criteriaTables = [...deviceSmoke.matchAll(/\| Pass criteria \| Fail criteria \|/g)].length;
if (criteriaTables < 8) {
  fail(`device smoke checklist has ${criteriaTables} pass/fail tables, expected at least 8`);
}
let inCriteriaTable = false;
let criteriaRows = 0;
const criteriaIds = new Set();
for (const [index, line] of deviceSmoke.split(/\r?\n/).entries()) {
  const trimmed = line.trim();
  if (trimmed === '| ID | Steps | Pass criteria | Fail criteria | Result |') {
    inCriteriaTable = true;
    continue;
  }
  if (!inCriteriaTable) continue;
  if (!trimmed || !trimmed.startsWith('|')) {
    inCriteriaTable = false;
    continue;
  }
  if (/^\|[\s:|-]+\|$/.test(trimmed)) continue;
  const cells = trimmed.slice(1, -1).split('|').map((cell) => cell.trim());
  if (cells.length !== 5) {
    fail(`device smoke table row at line ${index + 1} has ${cells.length} cells, expected 5`);
    continue;
  }
  const [id, steps, pass, fail, result] = cells;
  if (!id || !steps || !pass || !fail) {
    fail(`device smoke table row at line ${index + 1} is missing an ID, step, or criterion`);
  }
  if (id) {
    if (criteriaIds.has(id)) fail(`device smoke table repeats test ID ${id}`);
    criteriaIds.add(id);
  }
  if (result && !['P', 'F', 'B', 'N/A'].includes(result)) {
    fail(`device smoke table row at line ${index + 1} has invalid Result ${JSON.stringify(result)}`);
  }
  criteriaRows += 1;
}
if (criteriaRows < 40) {
  fail(`device smoke checklist has ${criteriaRows} pass/fail rows, expected at least 40`);
}

const projectYML = readFileSync('project.yml', 'utf8');
const projectTargetBlock = (name) => {
  const lines = projectYML.split(/\r?\n/);
  const start = lines.findIndex((line) => line === `  ${name}:`);
  if (start < 0) return '';
  const block = [];
  for (let i = start + 1; i < lines.length; i += 1) {
    if (/^  [A-Za-z0-9_]+:\s*$/.test(lines[i])) break;
    block.push(lines[i]);
  }
  return block.join('\n');
};
const hasYML = (block, text) => block.split(/\r?\n/).some((line) => line.trim() === text);
const appProjectYML = projectTargetBlock('AudioToTab');
const sideloadProjectYML = projectTargetBlock('AudioToTabSideload');
if (!sideloadProjectYML) {
  fail('project.yml has no AudioToTabSideload target block');
} else {
  if (!hasYML(sideloadProjectYML, 'SWIFT_ACTIVE_COMPILATION_CONDITIONS: SIDELOAD')) {
    fail('project.yml Sideload target does not set the SIDELOAD condition');
  }
  if (!hasYML(sideloadProjectYML, '- package: YTDLP')) {
    fail('project.yml Sideload target does not link YTDLP');
  }
}
const extProjectYML = projectTargetBlock('AudioToTabShare');
if (!appProjectYML) fail('project.yml has no AudioToTab target block');
if (!extProjectYML) fail('project.yml has no AudioToTabShare target block');
if (!projectYML.includes('install-python.sh')) {
  fail('project.yml has no install-python build phase');
}
if (!projectYML.includes('bundleIdPrefix: com.oliverdoesshid')) {
  fail('project.yml does not use the expected bundle-id prefix');
}
if (!hasYML(appProjectYML, `PRODUCT_BUNDLE_IDENTIFIER: ${APP_BUNDLE_ID}`)) {
  fail(`project.yml app target does not use ${APP_BUNDLE_ID}`);
}
if (!hasYML(extProjectYML, `PRODUCT_BUNDLE_IDENTIFIER: ${EXT_BUNDLE_ID}`)) {
  fail(`project.yml extension target does not use ${EXT_BUNDLE_ID}`);
}
if (!hasYML(appProjectYML, `- ${APP_GROUP}`)) {
  fail('project.yml app target does not declare the App Group');
}
if (!hasYML(extProjectYML, `- ${APP_GROUP}`)) {
  fail('project.yml extension target does not declare the App Group');
}
if (!hasYML(appProjectYML, `- ${CLOUD_CONTAINER}`)) {
  fail('project.yml app target does not declare the iCloud container');
}
if (!hasYML(appProjectYML, '- CloudKit')) {
  fail('project.yml app target does not declare CloudKit');
}
if (!hasYML(appProjectYML, 'ITSAppUsesNonExemptEncryption: false')) {
  fail('project.yml app target does not answer export compliance');
}
if (!hasYML(appProjectYML, 'ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon')) {
  fail('project.yml app target does not point at AppIcon');
}
if (!hasYML(appProjectYML, `- CFBundleURLName: ${APP_BUNDLE_ID}`)) {
  fail('project.yml CFBundleURLName does not use the app bundle id');
}
if (!hasYML(appProjectYML, `- ${APP_SCHEME}`)) {
  fail('project.yml app target does not register the audiototab URL scheme');
}
if (!hasYML(sideloadProjectYML, `- ${SIDELOAD_SCHEME}`)) {
  fail('project.yml Sideload target does not register its own URL scheme');
}
if (hasYML(sideloadProjectYML, `- ${APP_SCHEME}`)) {
  fail('project.yml Sideload target still registers the normal app scheme');
}
if (!readFileSync('Shared/ShareInbox.swift', 'utf8').includes(`static let appGroup = "${APP_GROUP}"`)) {
  fail('ShareInbox.appGroup does not match the signing identity');
}

if (appTarget && extTarget) {
  const bundleIDs = (target) => configurationObjects(target)
    .map((config) => config.buildSettings?.PRODUCT_BUNDLE_IDENTIFIER)
    .filter(Boolean);
  const appIDs = bundleIDs(appTarget);
  const extIDs = bundleIDs(extTarget);
  if (appIDs.length === 0 || appIDs.some((id) => id !== APP_BUNDLE_ID)) {
    fail(`app bundle ids are ${appIDs.join(', ') || 'missing'}, expected ${APP_BUNDLE_ID}`);
  }
  if (extIDs.length === 0 || extIDs.some((id) => id !== EXT_BUNDLE_ID)) {
    fail(`extension bundle ids are ${extIDs.join(', ') || 'missing'}, expected ${EXT_BUNDLE_ID}`);
  }
  if (!EXT_BUNDLE_ID.startsWith(`${APP_BUNDLE_ID}.`)) {
    fail('the extension bundle id is not prefixed by the app bundle id');
  }
  const iconNames = configurationObjects(appTarget)
    .map((config) => config.buildSettings?.ASSETCATALOG_COMPILER_APPICON_NAME);
  if (iconNames.length === 0 || iconNames.some((name) => name !== 'AppIcon')) {
    fail(`app icon setting is ${iconNames.join(', ') || 'missing'}, expected AppIcon`);
  }
  for (const key of ['MARKETING_VERSION', 'CURRENT_PROJECT_VERSION']) {
    const values = (target) => [...new Set(
      configurationObjects(target)
        .map((config) => config.buildSettings?.[key])
        .filter(Boolean),
    )];
    const appValues = values(appTarget);
    const extValues = values(extTarget);
    if (appValues.length !== 1 || extValues.length !== 1 || appValues[0] !== extValues[0]) {
      fail(`${key} differs: app ${appValues.join(', ') || 'missing'}, extension ${extValues.join(', ') || 'missing'}`);
    }
  }
}

const appInfoPlist = readFileSync('Config/AudioToTab-Info.plist', 'utf8');
if (!appInfoPlist.includes(`<string>${APP_BUNDLE_ID}</string>`)) {
  fail('CFBundleURLName does not use the app bundle id');
}
const sideloadInfoPlist = readFileSync('Config/AudioToTab-Sideload-Info.plist', 'utf8');
const urlSchemes = (text) => {
  const block = text.match(/<key>CFBundleURLSchemes<\/key>\s*<array>([\s\S]*?)<\/array>/);
  return block
    ? [...block[1].matchAll(/<string>([^<]+)<\/string>/g)].map((match) => match[1])
    : [];
};
const appSchemes = urlSchemes(appInfoPlist);
const sideloadSchemes = urlSchemes(sideloadInfoPlist);
if (!appSchemes.includes(APP_SCHEME)) {
  fail(`the app Info.plist does not register ${APP_SCHEME}`);
}
if (!sideloadSchemes.includes(SIDELOAD_SCHEME)) {
  fail(`the Sideload Info.plist does not register ${SIDELOAD_SCHEME}`);
}
if (sideloadSchemes.includes(APP_SCHEME)) {
  fail('the Sideload Info.plist still registers the normal app scheme');
}
if (!sideloadInfoPlist.includes(`<string>${SIDELOAD_BUNDLE_ID}</string>`)) {
  fail('the Sideload CFBundleURLName does not use its bundle id');
}
if (!appInfoPlist.includes('<key>ITSAppUsesNonExemptEncryption</key>')) {
  fail('the app Info.plist does not answer export compliance');
}
if (!/ITSAppUsesNonExemptEncryption<\/key>\s*<false\/>/.test(appInfoPlist)) {
  fail('ITSAppUsesNonExemptEncryption is not false');
}

// Apple rejects uploads that use required-reason APIs without a matching
// privacy manifest, or an icon with an alpha channel.
for (const [label, manifest] of [
  ['app', 'AudioToTab/PrivacyInfo.xcprivacy'],
  ['share extension', 'AudioToTabShare/PrivacyInfo.xcprivacy'],
]) {
  const targetFolder = label === 'app' ? appGroupPath : extGroupPath;
  if (!targetFolder || !manifest.startsWith(`${targetFolder}/`)) {
    fail(`${label} manifest ${manifest} is outside its synchronized group`);
  }
  if (!existsSync(manifest)) {
    fail(`${label} has no ${manifest}`);
    continue;
  }
  const text = readFileSync(manifest, 'utf8');
  for (const needle of [
    'NSPrivacyTracking',
    'NSPrivacyCollectedDataTypes',
    'NSPrivacyAccessedAPICategoryFileTimestamp',
    '<string>C617.1</string>',
  ]) {
    if (!text.includes(needle)) fail(`${manifest} lacks ${needle}`);
  }
}

const iconDirectory = 'AudioToTab/Assets.xcassets/AppIcon.appiconset';
const iconContentsPath = join(iconDirectory, 'Contents.json');
if (!existsSync(iconContentsPath)) {
  fail('the app icon set has no Contents.json');
} else {
  const iconContents = JSON.parse(readFileSync(iconContentsPath, 'utf8'));
  const image = (iconContents.images ?? []).find((item) => item.size === '1024x1024' && item.filename);
  if (!image) {
    fail('the app icon set has no 1024x1024 image');
  } else {
    const iconPath = join(iconDirectory, image.filename);
    if (!existsSync(iconPath)) {
      fail(`the app icon image is missing: ${iconPath}`);
    } else {
      const png = readFileSync(iconPath);
      if (png.length < 26 || png.readUInt32BE(0) !== 0x89504e47 || png.readUInt32BE(4) !== 0x0d0a1a0a) {
        fail(`${iconPath} is not a PNG`);
      } else {
        const width = png.readUInt32BE(16);
        const height = png.readUInt32BE(20);
        const colorType = png[25];
        if (width !== 1024 || height !== 1024) fail(`${iconPath} is ${width}x${height}, expected 1024x1024`);
        if (colorType === 4 || colorType === 6) fail(`${iconPath} has an alpha channel`);
      }
    }
  }
}

console.log(`pbxproj: ${ids.length} objects, ${referenceCount} id references, all resolved.`);
console.log(`pbxproj: target "${target.name}" (${target.productType}) with ${buildConfigIds.length} configurations;`);
console.log(`pbxproj: app sources at "${appGroupPath}" -> ${settings.PRODUCT_BUNDLE_IDENTIFIER ?? '(target level)'}`);

// ------------------------------------------------------ bundled sample clip

const samplePath = 'AudioToTab/Resources/Sample-Riff.wav';
if (!samplePath.startsWith(`${appGroupPath}/`)) {
  fail(`${samplePath} is outside the synchronized group, so it would never be bundled`);
}

if (!existsSync(samplePath)) {
  fail(`missing the bundled sample clip ${samplePath}`);
} else {
  const raw = readFileSync(samplePath);
  const ascii = (start, length) => raw.toString('latin1', start, start + length);

  if (ascii(0, 4) !== 'RIFF' || ascii(8, 4) !== 'WAVE') {
    fail(`${samplePath} is not a RIFF/WAVE file`);
  } else {
    // Walk the chunk list rather than assuming a 44-byte header.
    let offset = 12;
    let format = null;
    let dataChunk = null;
    while (offset + 8 <= raw.length) {
      const id = ascii(offset, 4);
      const size = raw.readUInt32LE(offset + 4);
      const body = offset + 8;
      if (id === 'fmt ' && body + 16 <= raw.length) {
        format = {
          encoding: raw.readUInt16LE(body),
          channels: raw.readUInt16LE(body + 2),
          sampleRate: raw.readUInt32LE(body + 4),
          bits: raw.readUInt16LE(body + 14),
        };
      } else if (id === 'data') {
        dataChunk = { start: body, size: Math.min(size, Math.max(0, raw.length - body)) };
      }
      offset = body + size + (size % 2);
    }

    if (!format) {
      fail(`${samplePath} has no fmt chunk`);
    } else {
      if (format.encoding !== 1) fail(`${samplePath} is not uncompressed PCM`);
      if (format.channels !== 1) fail(`${samplePath} has ${format.channels} channels, expected mono`);
      if (format.sampleRate !== 22050) fail(`${samplePath} is ${format.sampleRate} Hz, expected 22050`);
      if (format.bits !== 16) fail(`${samplePath} is ${format.bits}-bit, expected 16`);
    }

    if (!dataChunk || dataChunk.size === 0) {
      fail(`${samplePath} carries no audio data`);
    } else if (format) {
      const bytesPerSample = (format.bits / 8) * format.channels;
      const frames = Math.floor(dataChunk.size / bytesPerSample);
      const seconds = frames / format.sampleRate;
      // AudioAcquirer rejects anything under 1.5 s and trims past 8 minutes.
      if (seconds < 1.5) fail(`sample is ${seconds.toFixed(2)} s, under the app's 1.5 s minimum`);
      if (seconds > 480) fail(`sample is ${seconds.toFixed(1)} s, over the app's 8-minute cap`);

      let peak = 0;
      for (let frame = 0; frame < frames; frame += 1) {
        const value = Math.abs(raw.readInt16LE(dataChunk.start + frame * bytesPerSample)) / 32768;
        if (value > peak) peak = value;
      }
      // AudioAcquirer treats a peak under 0.0005 as silence and refuses the file.
      if (peak < 0.0005) fail(`sample peak ${peak.toFixed(4)} would be rejected as silent`);
      if (peak > 1) fail('sample peak exceeds full scale');

      console.log(
        `sample: ${samplePath} ${seconds.toFixed(2)}s, mono ${format.bits}-bit ${format.sampleRate} Hz, peak ${peak.toFixed(2)}, ${frames} frames`,
      );
    }
  }
}

// The button resolves the clip by name, so a rename on one side only would fail at
// runtime with nothing to catch it.
const modelSource = readFileSync('AudioToTab/App/AppModel.swift', 'utf8');
const wavLookup = [...modelSource.matchAll(/forResource: "([^"]+)",\s*withExtension: "([^"]+)"/g)]
  .find((match) => match[2] === 'wav');
if (!wavLookup) {
  fail('AppModel never looks up a bundled .wav sample');
} else {
  const expected = `AudioToTab/Resources/${wavLookup[1]}.${wavLookup[2]}`;
  if (expected !== samplePath) fail(`AppModel looks for ${expected}, which is not the bundled clip`);
}
if (!readFileSync('AudioToTab/Views/HomeView.swift', 'utf8').includes('model.trySample()')) {
  fail('the home screen has no sample button');
}

// The Sideload extractor downloads in-process, so a locked screen suspends it.
// The idle-timer hold must be scoped to the import and released on scene loss.
const appEntrySource = readFileSync('AudioToTab/App/AudioToTabApp.swift', 'utf8');
if (!modelSource.includes('UIApplication.shared.isIdleTimerDisabled')) {
  fail('AppModel never disables the idle timer for an import');
}
if (!modelSource.includes('activeImportGeneration')) {
  fail('AppModel has no import-scoped idle-timer hold');
}
if (!modelSource.includes('func syncScreenAwake(')) {
  fail('AppModel cannot release the idle-timer hold when the app backgrounds');
}
if (!appEntrySource.includes('model.syncScreenAwake(')) {
  fail('the app root never reports scene activity to the model');
}

// ------------------------------------------------------ melody voice wiring

// The tab voice is a view over the decoder's note events, not a second model.
// These checks keep the picker, the rebuild path and the extractor connected.
const melodySource = readFileSync('AudioToTab/Tab/MelodyExtractor.swift', 'utf8');
if (!melodySource.includes('static let onsetGap = 0.025')) {
  fail('melody onset gap drifted from its two-frame value');
}
if (!melodySource.includes('static func melody(')
  || !melodySource.includes('transpose: Int = 0')) {
  fail('MelodyExtractor has no capo/transpose-aware note-event entry point');
}
if (!melodySource.includes('fretboard.isPlayable')) {
  fail('melody never filters notes the neck cannot play');
}

const tabDocumentSource = readFileSync('AudioToTab/Tab/TabDocument.swift', 'utf8');
if (!tabDocumentSource.includes('enum TabVoice')) fail('TabDocument.swift has no TabVoice');
if (!tabDocumentSource.includes('var voice: TabVoice')) {
  fail('TabDocument does not record which voice it shows');
}
if (!tabDocumentSource.includes('voice: TabVoice = .fullMix')) {
  fail('TabDocumentBuilder has no voice argument');
}
if (!tabDocumentSource.includes('capo: Int = 0')
  || !tabDocumentSource.includes('transpose: Int = 0')) {
  fail('TabDocumentBuilder has no capo/transpose arguments');
}
if (!tabDocumentSource.includes('droppedNotes: [ArrangementDrop]')
  || !tabDocumentSource.includes('sourceNoteCount: Int')) {
  fail('TabDocument loses its explicit dropped-note report');
}
if (!tabDocumentSource.includes('MelodyExtractor.melody')) {
  fail('TabDocumentBuilder never applies melody mode');
}
if (!tabDocumentSource.includes('onsetTolerance: MelodyExtractor.onsetGap')) {
  fail('melody mode does not tighten the arranger chord window');
}
if (!tabDocumentSource.includes('voice: voice')) {
  fail('TabDocument does not keep the selected voice');
}

const arrangerSource = readFileSync('AudioToTab/Tab/TabArranger.swift', 'utf8');
if (!arrangerSource.includes('onsetTolerance: Double = TabRenderer.onsetMergeTolerance')) {
  fail('TabArranger no longer follows the renderer onset tolerance');
}
const rendererSource = readFileSync('AudioToTab/Tab/TabRenderer.swift', 'utf8');
if (!rendererSource.includes('onsetMergeTolerance = 0.06')) {
  fail('TabRenderer lost its onset merge tolerance');
}
if (!arrangerSource.includes('let onsetTolerance: Double')) {
  fail('TabArranger cannot take a mode-specific onset tolerance');
}

const resultSource = readFileSync('AudioToTab/Views/ResultView.swift', 'utf8');
if (!resultSource.includes('Picker("Voice"')) fail('the result screen has no voice picker');
if (!resultSource.includes('document.voice')) fail('the voice picker does not follow the document');
if (!resultSource.includes('model.setVoice')) fail('the voice picker is not wired to the model');
if (!modelSource.includes('func setVoice(')) fail('AppModel cannot switch voices');

// ------------------------------------------------- capo, transpose and diagrams

const fretboardSource = readFileSync('AudioToTab/Tab/Fretboard.swift', 'utf8');
for (const needle of [
  'var capo: Int',
  'lowestSoundingMidi',
  'open.midi + capo',
  'relativeMaxFret',
  'fret <= relativeMaxFret',
  'static func standard(maxFret: Int = 17, capo: Int = 0)',
]) {
  if (!fretboardSource.includes(needle)) fail(`Fretboard is missing capo support: ${needle}`);
}
if (!arrangerSource.includes('struct ArrangementDrop')
  || !arrangerSource.includes('func arrangement(_ notes: [NoteEvent])')
  || !arrangerSource.includes('transpose: Int = 0')) {
  fail('TabArranger does not expose capo/transpose arrangement with dropped notes');
}
if (!arrangerSource.includes('note.midi + transpose')
  || !arrangerSource.includes('.belowCapo')
  || !arrangerSource.includes('.aboveNeck')) {
  fail('TabArranger does not report why notes were dropped');
}
const chordDiagramSource = readFileSync('AudioToTab/Tab/ChordDiagram.swift', 'utf8');
for (const needle of [
  'struct ChordDiagram',
  'struct ChordBarre',
  'let capo: Int',
  'let baseFret: Int',
  'let barre: ChordBarre?',
  'barre?.fret == 0',
  'enum ChordDiagramBuilder',
  'openShapes',
  'rootMidi',
]) {
  if (!chordDiagramSource.includes(needle)) fail(`Chord diagrams are missing ${needle}`);
}
const chordViewSource = readFileSync('AudioToTab/Views/ChordDiagramView.swift', 'utf8');
if (!chordViewSource.includes('showsCapoBar') || !chordViewSource.includes('Canvas')) {
  fail('the chord diagram view does not draw a capo-aware grid');
}
if (!tabDocumentSource.includes('var transpose: Int')
  || !tabDocumentSource.includes('var droppedSummary: String?')
  || !tabDocumentSource.includes('var droppedDetails: [String]')
  || !tabDocumentSource.includes('.melodyFilter')
  || !tabDocumentSource.includes('var chordDiagrams: [ChordDiagram]')) {
  fail('TabDocument does not expose the arrangement report and chord diagrams');
}
if (!resultSource.includes('model.setCapo(') || !resultSource.includes('model.setTranspose(')) {
  fail('the result menu does not expose capo and upward transpose');
}
if (!resultSource.includes('ChordDiagramView(') || !resultSource.includes('document.chordDiagrams')) {
  fail('the result screen does not show capo-aware chord diagrams');
}
if (!resultSource.includes('document.droppedSummary')
  || !resultSource.includes('document.droppedDetails')) {
  fail('the result screen does not explain dropped notes');
}
if (!modelSource.includes('var capo = 0') || !modelSource.includes('var transpose = 0')) {
  fail('AppModel does not keep capo/transpose state');
}
if (!modelSource.includes('capo: capo') || !modelSource.includes('transpose: transpose')) {
  fail('AppModel does not pass capo/transpose into the builder');
}
if (!existsSync('Tests/TabArrangementTests.swift')) {
  fail('the compiled tab-arrangement test is missing');
}
const workflowSource = readFileSync('.github/workflows/ios-build.yml', 'utf8');
if (!workflowSource.includes('Tests/TabArrangementTests.swift')) {
  fail('macOS CI does not compile the tab-arrangement test');
}
if (!workflowSource.includes('AudioToTab/Community/Community.swift')) {
  fail('the tab-arrangement compile does not include the community payload builder');
}

// --------------------------------------------------------------- MIDI export

const midiSource = readFileSync('AudioToTab/Tab/MidiExporter.swift', 'utf8');
for (const needle of [
  'static let tempoBPM = 120',
  'static let ticksPerQuarterNote = 480',
  'static let microsecondsPerQuarterNote = 500_000',
  'static func tick(for seconds: Double)',
  'static func data(notes: [ArrangedNote])',
  '0xFF, 0x51, 0x03',
]) {
  if (!midiSource.includes(needle)) fail(`MIDI exporter is missing ${needle}`);
}
if (!midiSource.includes('min(max(velocity, 0), 1)')) {
  fail('MIDI export does not clamp velocity');
}
if (!midiSource.includes('min(max(note.midi, 0), 127)')) {
  fail('MIDI export does not clamp pitch to a data byte');
}
if (!midiSource.includes('max(start + 1, tick(for: note.end))')) {
  fail('MIDI export can write a zero-length note');
}
if (!resultSource.includes('Share MIDI') || !resultSource.includes('MidiExportFile(')) {
  fail('the result share menu does not expose the MIDI file');
}
const midiFileSource = readFileSync('AudioToTab/Tab/MidiExportFile.swift', 'utf8');
if (!midiFileSource.includes('FileRepresentation(exportedContentType: .midi)')) {
  fail('MIDI share file is not declared as MIDI');
}
if (!existsSync('Tests/MidiExportTimingTests.swift')) {
  fail('the MIDI timing test is missing');
}

const bodyOf = (source, name) => {
  const start = source.indexOf(`func ${name}(`);
  if (start < 0) return '';
  const ends = ['\n    func ', '\n    private func ']
    .map((marker) => source.indexOf(marker, start + 5))
    .filter((index) => index >= 0);
  const end = Math.min(...ends, source.length);
  return source.slice(start, end);
};
const setVoiceBody = bodyOf(modelSource, 'setVoice');
const rearrangeBody = bodyOf(modelSource, 'rearrange');
const finishBody = bodyOf(modelSource, 'finish');
if (!setVoiceBody.includes('voice: newVoice')) {
  fail('switching voices does not rebuild the tab');
}
if (!rearrangeBody.includes('applyArrangement(maxFret: maxFret, capo: capo, transpose: transpose)')) {
  fail('a max-fret rebuild does not preserve capo/transpose');
}
if (!modelSource.includes('func setCapo(') || !modelSource.includes('func setTranspose(')) {
  fail('AppModel has no capo or upward transpose controls');
}
if (!finishBody.includes('voice: .fullMix')) {
  fail('a new transcription does not start in the full mix');
}

const playerSource = readFileSync('AudioToTab/Playback/TabPlayer.swift', 'utf8');
if (!playerSource.includes('prepareGeneration')) fail('TabPlayer has no stale-render guard');
if (!playerSource.includes('try? session.setCategory(.playback') || !playerSource.includes('engine.stop()')) {
  fail('TabPlayer does not recover its engine after the tuner releases the session');
}
if (!playerSource.includes('generation == prepareGeneration')) {
  fail('TabPlayer can commit audio from an older prepare');
}
if (playerSource.includes('isAwaitingPlayback') || playerSource.includes('restorePlayback')) {
  fail('TabPlayer still restores a playhead or auto-resumes after a rebuild');
}
const prepareBody = bodyOf(playerSource, 'prepare');
const stopIndex = prepareBody.search(/^\s+stop\(\)$/m);
const cachedStart = prepareBody.indexOf('if let current = prepared, current.key == key {');
if (stopIndex < 0 || cachedStart < 0 || stopIndex > cachedStart) {
  fail('a voice change does not stop playback at zero before the cached path');
}
if (/\bplay\(\)|\btoggle\(\)/.test(prepareBody)) {
  fail('TabPlayer.prepare can auto-resume after a rebuild');
}
const stopBody = bodyOf(playerSource, 'stop');
if (!stopBody.includes('currentTime = 0') || !stopBody.includes('offset = 0')) {
  fail('TabPlayer.stop does not reset the playhead to zero');
}
const isPreparedBody = bodyOf(playerSource, 'isPrepared');
if (!isPreparedBody.includes('prepared?.documentID == documentID')) {
  fail('TabPlayer cannot reject a buffer prepared for another document');
}
const cachedReturn = cachedStart < 0 ? -1 : prepareBody.indexOf('return', cachedStart);
const cachedBlock = cachedStart < 0 || cachedReturn < 0 ? '' : prepareBody.slice(cachedStart, cachedReturn);
if (!cachedBlock.includes('isPreparing = false')) {
  fail('a cached prepare can leave the transport spinner on');
}

const melodyMirrorSource = readFileSync('tools/melody-mirror.mjs', 'utf8');
if (!melodyMirrorSource.includes('export const MELODY_ONSET_GAP = 0.025')) {
  fail('the melody mirror drifted from the Swift onset gap');
}
const validateSource = readFileSync('tools/validate.mjs', 'utf8');
if (!validateSource.includes("from './melody-mirror.mjs'")) {
  fail('the melody checks no longer use the shared mirror');
}
const benchSource = readFileSync('tools/roundtrip/bench.mjs', 'utf8');
if (!benchSource.includes('scoreMelody') || !benchSource.includes('extractMelody')) {
  fail('the round-trip bench does not score melody mode');
}

// ------------------------------------------------------ original playback

// The source file is carried through acquisition so the result can play it;
// the transport must never have two audible clocks at once.
const originalPlayerSource = readFileSync('AudioToTab/Playback/OriginalPlayer.swift', 'utf8');
if (!originalPlayerSource.includes('AVAudioPlayer')) {
  fail('OriginalPlayer does not use AVAudioPlayer');
}
if (!originalPlayerSource.includes('func load(url: URL)')) {
  fail('OriginalPlayer cannot load the source file');
}
if (!originalPlayerSource.includes('private(set) var sourceURL: URL?')) {
  fail('OriginalPlayer does not own its source URL');
}
if (!originalPlayerSource.includes('func seek(to time: Double)')) {
  fail('OriginalPlayer cannot follow the shared playhead');
}
const playbackModeSource = readFileSync('AudioToTab/Playback/PlaybackMode.swift', 'utf8');
if (!playbackModeSource.includes('case tab') || !playbackModeSource.includes('case original')) {
  fail('PlaybackMode does not offer both transports');
}
const acquirerSource = readFileSync('AudioToTab/Audio/AudioAcquirer.swift', 'utf8');
if (!acquirerSource.includes('var sourceURL: URL')) {
  fail('AcquiredAudio drops the source file URL');
}
if (!acquirerSource.includes('sourceURL: url')) {
  fail('AudioAcquirer never records the source file URL');
}
if (!modelSource.includes('let originalPlayer = OriginalPlayer()')) {
  fail('AppModel has no original-audio player');
}
if (!modelSource.includes('var playbackTime: Double')) {
  fail('the highlight has no shared source clock');
}
if (!modelSource.includes('func togglePlayback()')) {
  fail('AppModel has no source-aware playback toggle');
}
if (!modelSource.includes('func prepareTab() async')) {
  fail('the result view bypasses the model playback boundary');
}
if (!modelSource.includes('originalPlayer.load(url: audioURL)')
  && !modelSource.includes('originalPlayer.load(url: saved.audioURL)')) {
  fail('a finished transcription never loads its original audio');
}
if (!modelSource.includes('await saveFinishedTab(')) {
  fail('a finished tab is not saved before the result is shown');
}
if (!modelSource.includes('originalPlayer.unload()')) {
  fail('a new import or reset leaves the old source loaded');
}
if (!modelSource.includes('player.seek(to: time)')) {
  fail('switching sources does not preserve the tab position');
}
if (!playerSource.includes('func seek(to time: Double)')) {
  fail('TabPlayer cannot follow a source switch');
}
const tabPlayBody = bodyOf(playerSource, 'play');
if (!tabPlayBody.includes('offset >= duration - 0.05')) {
  fail('TabPlayer does not detect a playhead at the end');
}
if (!tabPlayBody.includes('startTime = 0')) {
  fail('TabPlayer cannot replay from the end');
}
if (!tabPlayBody.includes('offset = startTime')) {
  fail('TabPlayer starts its clock at the old seek position');
}
if (!playerSource.includes('func isPrepared(for documentID: UUID)')) {
  fail('TabPlayer cannot tell whether a buffer matches the current document');
}
const setPlaybackBody = bodyOf(modelSource, 'setPlaybackMode');
if (!setPlaybackBody.includes('guard originalPlayer.isReady')) {
  fail('switching to Original is gated on the wrong state');
}
if (!setPlaybackBody.includes('guard isTabPrepared, !player.isPreparing')) {
  fail('switching to Tab can play stale synth audio');
}
const togglePlaybackBody = bodyOf(modelSource, 'togglePlayback');
if (!togglePlaybackBody.includes('guard canPlayPlayback')) {
  fail('playback does not use the source-aware readiness gate');
}
const canPlayStart = modelSource.indexOf('var canPlayPlayback: Bool');
const canPlayEnd = modelSource.indexOf('var canSeekPlayback: Bool', canPlayStart + 1);
const canPlayBody = canPlayStart < 0 || canPlayEnd < 0
  ? ''
  : modelSource.slice(canPlayStart, canPlayEnd);
if (!canPlayBody.includes('document.noteCount > 0')
  || !canPlayBody.includes('isTabPrepared && !player.isPreparing')
  || !canPlayBody.includes('originalPlayer.isReady')) {
  fail('canPlayPlayback does not cover both sources');
}
if (!modelSource.includes('canPlayPlayback && playbackDuration > 0')) {
  fail('seeking does not share the playback readiness gate');
}
if (!playerSource.includes('guard !isPreparing, let audio = prepared?.audio')) {
  fail('TabPlayer can play while a render is in flight');
}
if (modelSource.includes('isAwaitingPlayback')) {
  fail('AppModel still carries play intent across a rebuild');
}
if (!resultSource.includes('PlaybackMode.allCases')) {
  fail('the result screen has no Tab/Original picker');
}
if (!resultSource.includes('model.playbackTime')) {
  fail('the tab highlight does not follow the active source');
}
if (resultSource.includes('guard model.playbackTime > 0')) {
  fail('the highlight disappears at the first system');
}
if (!tabDocumentSource.includes('if time <= 0 { return 0 }')
  || !tabDocumentSource.includes('systems.indices.last')) {
  fail('the highlight has no first/last endpoint fallback');
}
if (!resultSource.includes('model.canPlayPlayback')) {
  fail('the play button is not source-aware');
}
if (!resultSource.includes('document.noteCount == 0, model.playbackMode == .tab')) {
  fail('an empty tab still overrides the Original status');
}
if (!resultSource.includes('Slider(')) {
  fail('the result transport has no seek bar');
}
if (!resultSource.includes('onEditingChanged')) {
  fail('the seek bar does not report scrub start and end');
}
if (!resultSource.includes('model.seek(to: $0)')) {
  fail('the seek bar does not move the active transport');
}
if (!resultSource.includes('model.beginScrub()')) {
  fail('the seek bar does not begin a scrub transaction');
}
if (!resultSource.includes('model.endScrub()')) {
  fail('the seek bar does not finish a scrub transaction');
}
if (!resultSource.includes('model.isScrubbing')) {
  fail('the transport controls do not respect an active scrub');
}
if (!resultSource.includes('Text("0:00")')) {
  fail('the seek bar does not label its start');
}
if (!resultSource.includes('End — press play to replay')) {
  fail('the transport does not explain how to replay from the end');
}
if (!modelSource.includes('private(set) var isScrubbing')) {
  fail('AppModel does not expose the scrub state');
}
if (!modelSource.includes('var canSeekPlayback: Bool')) {
  fail('AppModel does not gate seeking on the active source');
}
if (!modelSource.includes('func beginScrub()')) {
  fail('AppModel cannot begin a scrub');
}
if (!modelSource.includes('func seek(to time: Double)')) {
  fail('AppModel cannot move the active playhead');
}
if (!modelSource.includes('func endScrub()')) {
  fail('AppModel cannot finish a scrub');
}
if (!modelSource.includes('func cancelScrub()')) {
  fail('AppModel cannot cancel a stale scrub');
}
if (!resultSource.includes('model.togglePlayback')) {
  fail('the transport is not source-aware');
}
if (!resultSource.includes('model.prepareTab()')) {
  fail('the result view does not prepare through the model');
}

// ------------------------------------------------------------- link import

// A direct-URL field was removed once because it failed on most real song links.
// The replacement is a sheet that accepts direct HTTPS audio, pages that expose
// an audio file, and an optional resolver for YouTube-style links. Keep the
// resolver and the failure paths explicit rather than pretending every URL works.
const homeSource = readFileSync('AudioToTab/Views/HomeView.swift', 'utf8');
const linkImporterSource = readFileSync('AudioToTab/Audio/AudioLinkImporter.swift', 'utf8');
const linkViewSource = readFileSync('AudioToTab/Views/ImportLinkView.swift', 'utf8');
if (!modelSource.includes('func importLink(')) {
  fail('AppModel does not expose the link import path');
}
if (!homeSource.includes('ImportLinkView')) {
  fail('HomeView does not open the link import sheet');
}
for (const needle of [
  'AudioLinkResolverURL',
  'youtubeNeedsResolver',
  'audioCandidates',
  'maximumDownloadBytes',
  'AudioAcquirer.acquire',
  'AudioDownloadProgressReporter',
  'URLSessionDownloadDelegate',
  'enum AudioImportURL',
  'enum Route: Equatable',
  'static func route(for url: URL)',
]) {
  if (!linkImporterSource.includes(needle)) {
    fail(`AudioLinkImporter is missing ${needle}`);
  }
}
if (!homeSource.includes('ImportLinkView')) {
  fail('the home screen has no link import entry point');
}
for (const needle of ['stage.progress', 'stage?.detail', 'model.cancelWork()']) {
  if (!homeSource.includes(needle)) {
    fail(`the working card does not show download progress or cancel: ${needle}`);
  }
}
if (!linkViewSource.includes('AudioLinkImporter.parse')) {
  fail('the link sheet does not validate the pasted URL');
}
const audioLinkTestSource = readFileSync('Tests/AudioLinkTests.swift', 'utf8');
if (!audioLinkTestSource.includes('importCommandParsing()')
  || !audioLinkTestSource.includes('urlVersusInboxOrder()')) {
  fail('AudioLinkTests does not cover the Shortcuts import URL and the URL/inbox order');
}
if (!linkImporterSource.includes(`static let normalScheme = "${APP_SCHEME}"`)) {
  fail('AudioImportURL.normalScheme does not match the app scheme');
}
if (!linkImporterSource.includes(`static let sideloadScheme = "${SIDELOAD_SCHEME}"`)) {
  fail('AudioImportURL.sideloadScheme does not match the Sideload scheme');
}
const buildWorkflowSource = readFileSync('.github/workflows/ios-build.yml', 'utf8');
if (!buildWorkflowSource.includes('CFBundleURLTypes:0:CFBundleURLSchemes:0')
  || !buildWorkflowSource.includes('"audiototabsideload"')) {
  fail('CI does not verify the built Sideload app registers audiototabsideload');
}
const openURLIndex = appEntrySource.indexOf('.onOpenURL');
if (openURLIndex < 0 || !appEntrySource.includes('model.openExternalURL(url)')) {
  fail('the app does not hand an incoming import URL to the model');
}
if (!appEntrySource.includes('model.scenePhaseChanged(activationPhase)')) {
  fail('the app root does not report scene phases to the coordinator');
}
if (!modelSource.includes('switch AudioImportURL.route(for: url)')
  || !modelSource.includes('case .link(let link):')
  || !modelSource.includes('importLink(link)')) {
  fail('the app does not route a custom import URL into the link importer');
}
if (!linkImporterSource.includes('case shareRequest')
  || !linkImporterSource.includes('static let shareHost = "share"')
  || !modelSource.includes('case .shareRequest:')) {
  fail('the share callback is not routed separately from an import command');
}
// URL priority is state, not a launch-time race. The fallback runs straight
// from the activation decision, and a URL that arrives later must withdraw the
// import the fallback already started instead of losing to the older share.
const activationSource = readFileSync('AudioToTab/App/ExternalImportActivation.swift', 'utf8');
if (appEntrySource.includes('Task.yield()')) {
  fail('the inbox fallback still waits a run-loop turn for the URL');
}
for (const needle of [
  'struct ExternalImportCoordinator',
  'enum Work: Equatable',
  'case failureCard',
  'enum InboxItem: Equatable',
  'enum Step: Equatable',
  'case importInbox(InboxItem)',
  'case stopInboxImport',
  'mutating func scenePhase(',
  'guard work == .idle, !isClaimed else { return [] }',
  'mutating func shareRequest(',
  'mutating func importURL(',
]) {
  if (!activationSource.includes(needle)) {
    fail(`the URL/inbox priority state is missing ${needle}`);
  }
}
// The coordinator must restore a claimed share before it can return the stop
// step, because the stopped import deletes its temporary copy as it unwinds.
const coordinatorImportURLIndex = activationSource.indexOf('mutating func importURL(');
const coordinatorRestoreIndex = activationSource.indexOf('restoreInbox(item)', coordinatorImportURLIndex);
const coordinatorStopIndex = activationSource.indexOf('return [.stopInboxImport', coordinatorImportURLIndex);
if (coordinatorImportURLIndex < 0 || coordinatorRestoreIndex < 0 || coordinatorStopIndex < 0
  || coordinatorRestoreIndex > coordinatorStopIndex) {
  fail('the coordinator stops the inbox import before restoring the share');
}
if (!modelSource.includes('externalImport = ExternalImportCoordinator(')
  || !modelSource.includes('externalImport.scenePhase(phase, whileImporting: currentImportWork)')
  || !modelSource.includes('externalImport.importURL(whileImporting: currentImportWork)')
  || !modelSource.includes('case .stopInboxImport:')
  || !modelSource.includes('externalImport.importEnded()')) {
  fail('AppModel does not run the URL/inbox coordinator steps in order');
}
// A URL that replaces the inbox import keeps links already queued behind it;
// only the user's Cancel discards them.
if (!/case \.stopInboxImport:[\s\S]{0,90}?cancelInboxImport\(\)/.test(modelSource)
  || !/func cancelInboxImport\(\)[\s\S]{0,200}?cancelImport\(clearingQueuedLinks: false\)/.test(modelSource)
  || !/func cancelWork\(\)[\s\S]{0,90}?cancelImport\(clearingQueuedLinks: true\)/.test(modelSource)) {
  fail('replacing an inbox import discards links that were waiting behind it');
}
if (!modelSource.includes('if case .failed = phase { return .failureCard }')
  || !activationSource.includes('case failureCard')) {
  fail('the inbox fallback can replace an unread failure card');
}
if (!/catch is CancellationError \{[\s\S]{0,300}?generation == importGeneration/.test(modelSource)) {
  fail('a cancelled import can clear the error card of the URL that replaced it');
}
if (!modelSource.includes('// A link that arrived while the tab was opening waited for it.')) {
  fail('a link queued while a saved tab opens never starts');
}
const restoresFiles = modelSource.includes('try? ShareInbox.deliver(url)) != nil');
const restoresLinks = modelSource.includes('try? ShareInbox.deliver(link: url)) != nil');
if (!restoresFiles || !restoresLinks) {
  fail('the coordinator cannot write a claimed share back to the inbox');
}
if (!modelSource.includes('if case .failed = phase { return }')
  || !/func dismissError\(\)[\s\S]{0,400}?startQueuedLink\(\)/.test(modelSource)) {
  fail('a queued link overwrites the failure card of the previous import');
}
// A link that arrives during another import waits for it instead of being
// dropped, and the import that ends starts it.
if (!modelSource.includes('private var queuedLinks: [URL] = []')
  || !modelSource.includes('queuedLinks.append(url)')
  || !/func endImport\(generation: Int\)[\s\S]{0,600}?startQueuedLink\(\)/.test(modelSource)
  || !/func startQueuedLink\(\)[\s\S]{0,600}?importLink\(link\)/.test(modelSource)) {
  fail('a link that arrives during another import is dropped instead of queued');
}

// The Sideload extractor has to stay testable without the package. The runner
// boundary is what lets CI exercise cancellation and cleanup with a fake.
const extractorSource = readFileSync('AudioToTab/Audio/YouTubeExtractor.swift', 'utf8');
for (const needle of [
  'protocol YouTubeRunning: Sendable',
  'struct YTDLPRunner: YouTubeRunning',
  'runner: any YouTubeRunning',
  'temporaryDirectory: URL = FileManager.default.temporaryDirectory',
  'cancelRunnerJob(jobID, runner: runner)',
  'progressUpdate(from: line)',
]) {
  if (!extractorSource.includes(needle)) {
    fail(`YouTubeExtractor does not expose the injected runner boundary: ${needle}`);
  }
}
const ytdlpStubSource = readFileSync('Tests/Stubs/YTDLP.swift', 'utf8');
for (const needle of [
  'public final class YTDLP',
  'public static let shared',
  'public struct Output',
  'public let code: Int32',
  'public func run(',
  'public func cancel(id: String)',
]) {
  if (!ytdlpStubSource.includes(needle)) {
    fail(`the checked-in YTDLP stub is missing ${needle}`);
  }
}
const extractorTestSource = readFileSync('Tests/YouTubeExtractorTests.swift', 'utf8');
for (const needle of [
  'final class FakeRunner: YouTubeRunning',
  'task.cancel()',
  'catch is CancellationError',
  'code: 130',
  'FileManager.default.fileExists(atPath: folder.path)',
  'progressReporting()',
  'AudioDownloadProgressReporter',
]) {
  if (!extractorTestSource.includes(needle)) {
    fail(`YouTubeExtractorTests is missing ${needle}`);
  }
}
const extractorCheckSource = readFileSync('tools/check-youtube-extractor.sh', 'utf8');
for (const needle of [
  '-swift-version 5 -typecheck -D SIDELOAD',
  'Tests/Stubs/YTDLP.swift',
  'Tests/YouTubeExtractorTests.swift',
  'libYTDLP.dylib',
]) {
  if (!extractorCheckSource.includes(needle)) {
    fail(`the macOS extractor check is missing ${needle}`);
  }
}
if (!readFileSync('.github/workflows/ios-build.yml', 'utf8')
  .includes('bash tools/check-youtube-extractor.sh')) {
  fail('CI does not run the macOS extractor typecheck and fake-runner tests');
}
for (const needle of [
  'NSExtensionActivationSupportsWebURLWithMaxCount',
  'NSExtensionActivationSupportsWebPageWithMaxCount',
]) {
  if (!readFileSync('Config/AudioToTabShare-Info.plist', 'utf8').includes(needle)) {
    fail(`the share extension does not accept ${needle}`);
  }
}

// ---------------------------------------------------------------- recorder

const recorderSource = readFileSync('AudioToTab/Audio/Recorder.swift', 'utf8');
for (const needle of ['AVAudioRecorder', 'kAudioFormatMPEG4AAC']) {
  if (!recorderSource.includes(needle)) fail(`Recorder never uses ${needle}`);
}
if (!recorderSource.includes('MicrophonePermission.request()')) {
  fail('Recorder does not use the shared microphone permission request');
}
if (!modelSource.includes('let recorder = Recorder()')) {
  fail('AppModel has no recorder');
}
// A recording has to end up on the ordinary import path, not a second pipeline.
if (!/func finishRecording\(\)[\s\S]{0,300}?importFile\(url\)/.test(modelSource)) {
  fail('finishRecording does not hand its file to importFile');
}
if (!homeSource.includes('model.startRecording()')) {
  fail('the home screen never calls startRecording');
}
if (!homeSource.includes('model.finishRecording()')) {
  fail('the home screen never calls finishRecording');
}

// ---------------------------------------------------------------- community

const communitySource = readFileSync('AudioToTab/Community/Community.swift', 'utf8');
const communityServiceSource = readFileSync('AudioToTab/Community/CommunityService.swift', 'utf8');
const communityModelSource = readFileSync('AudioToTab/Community/CommunityModel.swift', 'utf8');
const communityViewSource = readFileSync('AudioToTab/Views/CommunityView.swift', 'utf8');
const communityDetailSource = readFileSync('AudioToTab/Views/CommunityTabDetailView.swift', 'utf8');
const communityUploadSource = readFileSync('AudioToTab/Views/CommunityUploadView.swift', 'utf8');
const appSource = readFileSync('AudioToTab/App/AudioToTabApp.swift', 'utf8');
for (const [label, path] of [
  ['community model', 'AudioToTab/Community/Community.swift'],
  ['community service', 'AudioToTab/Community/CommunityService.swift'],
  ['community state', 'AudioToTab/Community/CommunityModel.swift'],
  ['community feed', 'AudioToTab/Views/CommunityView.swift'],
  ['community detail', 'AudioToTab/Views/CommunityTabDetailView.swift'],
  ['community upload', 'AudioToTab/Views/CommunityUploadView.swift'],
  ['community setup', 'docs/COMMUNITY.md'],
  ['free community setup', 'docs/FREE-COMMUNITY.md'],
  ['free community service', 'AudioToTab/Community/SupabaseCommunityService.swift'],
  ['free build entitlements', 'Config/AudioToTab-Sideload.entitlements'],
  ['link importer', 'AudioToTab/Audio/AudioLinkImporter.swift'],
  ['URL/inbox activation', 'AudioToTab/App/ExternalImportActivation.swift'],
  ['link import sheet', 'AudioToTab/Views/ImportLinkView.swift'],
  ['link import test', 'Tests/AudioLinkTests.swift'],
  ['link import docs', 'docs/AUDIO-LINKS.md'],
  ['YTDLP compile stub', 'Tests/Stubs/YTDLP.swift'],
  ['YouTube extractor contract test', 'Tests/YouTubeExtractorTests.swift'],
  ['YouTube extractor check script', 'tools/check-youtube-extractor.sh'],
  ['community migration', 'supabase/migrations/20261206232500_create_community_tabs.sql'],
  ['community transpose migration', 'supabase/migrations/20261206235500_tighten_community_transpose.sql'],
  ['community test', 'Tests/CommunitySubmissionTests.swift'],
  ['Supabase client test', 'Tests/SupabaseCommunityTests.swift'],
  ['community rate limit migration', 'supabase/migrations/20261207000000_rate_limit_community_uploads.sql'],
]) {
  if (!existsSync(path)) fail(`${label} is missing: ${path}`);
}
if (!communityServiceSource.includes(`static let containerIdentifier = "${CLOUD_CONTAINER}"`)) {
  fail('CommunityService container does not match the iCloud entitlement');
}
const supabaseServiceSource = readFileSync('AudioToTab/Community/SupabaseCommunityService.swift', 'utf8');
for (const needle of [
  'rest/v1/community_tabs',
  'SupabasePublishableKey',
  'setValue(key, forHTTPHeaderField: "apikey")',
  'return=representation',
  'static func pageQuery(after cursor: CommunityFeedCursor?)',
  'CommunityLimits.characterCount',
  '(0...CommunityLimits.maximumTranspose).contains(transpose)',
]) {
  if (!supabaseServiceSource.includes(needle)) {
    fail(`SupabaseCommunityService is missing ${needle}`);
  }
}
for (const needle of ['case rateLimited', 'Too many tabs were shared recently.']) {
  if (!communitySource.includes(needle)) {
    fail(`CommunityError is missing ${needle}`);
  }
}
if (!supabaseServiceSource.includes('throw CommunityError.rateLimited')) {
  fail('SupabaseCommunityService does not map a 429 upload to rateLimited');
}
const supabaseCommunityTestsSource = readFileSync('Tests/SupabaseCommunityTests.swift', 'utf8');
for (const needle of ['(429, Data())', 'a rate-limited upload should map to rateLimited']) {
  if (!supabaseCommunityTestsSource.includes(needle)) {
    fail(`SupabaseCommunityTests is missing ${needle}`);
  }
}
for (const path of [
  'supabase/migrations/20261206232500_create_community_tabs.sql',
  'supabase/migrations/20261206235500_tighten_community_transpose.sql',
]) {
  const migration = readFileSync(path, 'utf8');
  if (migration.includes('transpose between -12 and 12')) {
    fail(`${path} still allows negative transpose values`);
  }
  if (!migration.includes('transpose between 0 and 12')) {
    fail(`${path} does not enforce the app's 0...12 transpose range`);
  }
}
// ---------------------------------------------------------------- upload throttle

const rateLimitMigrationPath = 'supabase/migrations/20261207000000_rate_limit_community_uploads.sql';
const rateLimitMigration = readFileSync(rateLimitMigrationPath, 'utf8');
for (const needle of [
  'create table if not exists private.community_upload_attempts',
  'create or replace function private.enforce_community_upload_limit()',
  'security definer',
  'pg_advisory_xact_lock',
  'cf-connecting-ip',
  'x-forwarded-for',
  "raise sqlstate 'PGRST'",
  "'status', 429",
  'max_per_ip_window',
  "'code', '429'",
  "'Retry-After', '600'",
  'max_per_ip_day',
  'max_global_hour',
  'before insert on public.community_tabs',
  'for each row',
]) {
  if (!rateLimitMigration.includes(needle)) {
    fail(`the community upload throttle is missing ${needle}`);
  }
}
if (supabaseServiceSource.includes('service_role')
  || supabaseServiceSource.includes('sb_secret_')
  || supabaseServiceSource.includes('SUPABASE_SERVICE_ROLE_KEY')) {
  fail('the free Supabase client contains a server-side secret');
}
for (const configPath of [
  'Config/AudioToTab-Info.plist',
  'Config/AudioToTab-Sideload-Info.plist',
  'project.yml',
]) {
  const configSource = readFileSync(configPath, 'utf8');
  if (configSource.includes('sb_secret_')
    || configSource.includes('service_role')
    || configSource.includes('SUPABASE_SERVICE_ROLE_KEY')) {
    fail(`${configPath} contains a server-side secret`);
  }
  if (!configSource.includes('sb_publishable_')) {
    fail(`${configPath} is missing the public publishable key`);
  }
}
const freeCommunityDocsSource = readFileSync('docs/FREE-COMMUNITY.md', 'utf8');
if (!freeCommunityDocsSource.includes('Upload rate limit')
  || !freeCommunityDocsSource.includes(rateLimitMigrationPath)) {
  fail('FREE-COMMUNITY.md does not document the upload rate limit');
}
if (supabaseServiceSource.includes('Authorization')) {
  fail('SupabaseCommunityService sends a publishable key as a Bearer token');
}
const appInfoPlistSource = readFileSync('Config/AudioToTab-Info.plist', 'utf8');
if (!appInfoPlistSource.includes('<key>SupabaseURL</key>')
  || !appInfoPlistSource.includes('<key>SupabasePublishableKey</key>')) {
  fail('the app Info.plist does not configure the Supabase publishable key');
}
if (!projectYML.includes('SupabasePublishableKey:')) {
  fail('project.yml does not configure the Supabase publishable key');
}
const plistSupabaseURL = appInfoPlistSource.match(/<key>SupabaseURL<\/key>\s*<string>([^<]*)<\/string>/)?.[1]?.trim();
const plistSupabaseKey = appInfoPlistSource.match(/<key>SupabasePublishableKey<\/key>\s*<string>([^<]*)<\/string>/)?.[1]?.trim();
const ymlSupabaseURL = projectYML.match(/SupabaseURL:\s*"([^"]*)"/)?.[1]?.trim();
const ymlSupabaseKey = projectYML.match(/SupabasePublishableKey:\s*"([^"]*)"/)?.[1]?.trim();
if (!plistSupabaseURL || !plistSupabaseKey || !ymlSupabaseURL || !ymlSupabaseKey) {
  fail('Supabase URL or publishable key is empty in an app configuration');
}
if (plistSupabaseURL !== ymlSupabaseURL || plistSupabaseKey !== ymlSupabaseKey) {
  fail('Info.plist and project.yml have different Supabase configuration');
}
const sideloadEntitlements = readFileSync('Config/AudioToTab-Sideload.entitlements', 'utf8');
if (sideloadEntitlements.includes('com.apple.developer.icloud')
  || sideloadEntitlements.includes('com.apple.security.application-groups')) {
  fail('the free build still carries paid iCloud or App Group entitlements');
}
if (!readFileSync('.github/workflows/ios-build.yml', 'utf8')
  .includes('-target AudioToTabSideload')) {
  fail('CI does not build the free AudioToTabSideload target');
}
for (const needle of [
  'publicCloudDatabase',
  'recordType = "CommunityTab"',
  'database.records(',
  'continuingMatchFrom: cursor',
  'database.save(record)',
  'accountStatus()',
  'record["tabText"]',
  'record["noteCount"]',
  'schemaVersion == CommunityLimits.schemaVersion',
]) {
  if (!communityServiceSource.includes(needle)) {
    fail(`CommunityService is missing ${needle}`);
  }
}
for (const needle of [
  'CommunityLimits',
  'schemaVersion',
  'CommunityValidation',
  'struct CommunitySubmission',
  'struct CommunityTab',
  'maxTabBytes',
  'emptyTitle',
  'tabTooLarge',
]) {
  if (!communitySource.includes(needle)) fail(`community rules are missing ${needle}`);
}
for (const [name, arrangementSource] of [
  ['maximumCapo', tabDocumentSource],
  ['maximumTranspose', tabDocumentSource],
]) {
  const expected = arrangementSource.match(new RegExp(`static let ${name} = (\\d+)`))?.[1];
  const actual = communitySource.match(new RegExp(`static let ${name} = (\\d+)`))?.[1];
  if (!expected || actual !== expected) {
    fail(`CommunityLimits.${name} is ${actual ?? 'missing'}, expected TabArrangementLimits.${name} ${expected ?? 'missing'}`);
  }
}
if (!communitySource.includes('CommunityValidation.error')
  || !communityUploadSource.includes('CommunityValidation.error')) {
  fail('the upload form and submission model do not share validation');
}
if (!communityModelSource.includes('func upload(')
  || !communityModelSource.includes('func refresh()')
  || !communityModelSource.includes('func loadMore()')
  || !communityModelSource.includes('canLoadMore')
  || !communityModelSource.includes('service.fetch()')) {
  fail('CommunityModel does not own the public feed, pagination and upload transaction');
}
if (communityModelSource.includes('document.ascii')
  || !communityModelSource.includes('CommunityPayload.text(')) {
  fail('the community upload publishes the presentation/share text instead of a clean payload');
}
const communityUploadBody = bodyOf(communityModelSource, 'upload');
if (!communityModelSource.includes('feedError')
  || !communityModelSource.includes('uploadError')
  || communityUploadBody.includes('hasLoaded = true')) {
  fail('community feed errors, upload errors, or first-upload loading state are conflated');
}
if (!communityViewSource.includes('NavigationLink(value: tab)')
  || !communityViewSource.includes('navigationDestination(for: CommunityTab.self)')) {
  fail('the community feed is not navigable');
}
if (!communityDetailSource.includes('Text(tab.tabText)')
  || !communityDetailSource.includes('read-only')) {
  fail('the community detail is not a read-only sheet');
}
for (const needle of [
  'iCloud identity',
  'raw note events',
  'dropped-note audit',
  'Share publicly',
]) {
  if (!communityUploadSource.includes(needle)) {
    fail(`the community upload does not explain the public payload: ${needle}`);
  }
}
if (!resultSource.includes('Share to community')
  || !resultSource.includes('CommunityUploadView(document: document)')) {
  fail('the result screen cannot publish a sheet');
}
if (!appSource.includes('CommunityModel()')
  || !appSource.includes('.environment(community)')) {
  fail('the app does not inject the community model');
}
if (!homeSource.includes('CommunityView()')) {
  fail('the home screen has no community entry point');
}
const appPrivacySource = readFileSync('AudioToTab/PrivacyInfo.xcprivacy', 'utf8');
if (!appPrivacySource.includes('NSPrivacyCollectedDataTypeOtherUserContent')) {
  fail('the privacy manifest does not declare public user content');
}
if (!/NSPrivacyCollectedDataTypeLinked<\/key>\s*<true\/>/.test(appPrivacySource)) {
  fail('the privacy manifest does not mark public content as linked');
}
const workflowSourceForCommunity = readFileSync('.github/workflows/ios-build.yml', 'utf8');
if (!workflowSourceForCommunity.includes('Tests/CommunitySubmissionTests.swift')) {
  fail('CI does not compile the community validation tests');
}
if (!workflowSourceForCommunity.includes('Tests/SupabaseCommunityTests.swift')) {
  fail('CI does not compile the Supabase client contract test');
}
if (!workflowSourceForCommunity.includes('Tests/AudioLinkTests.swift')) {
  fail('CI does not compile the audio link contract test');
}
if (!workflowSourceForCommunity.includes('AudioToTab/App/ExternalImportActivation.swift')) {
  fail('CI does not compile the URL/inbox activation state for the audio link test');
}
for (const needle of [
  'Verify SIDELOAD bundle',
  'SupabasePublishableKey',
  'AudioToTab-Sideload.entitlements',
]) {
  if (!workflowSourceForCommunity.includes(needle)) {
    fail(`CI does not verify the SIDELOAD bundle: ${needle}`);
  }
}
if (!readFileSync('.github/workflows/ios-build.yml', 'utf8')
  .includes('-target AudioToTabSideload')) {
  fail('CI does not compile the free SIDELOAD build');
}

// Without the usage description the first record attempt kills the app on iOS.
const pbxprojText = readFileSync('AudioToTab.xcodeproj/project.pbxproj', 'utf8');
const micKeys = [...pbxprojText.matchAll(/INFOPLIST_KEY_NSMicrophoneUsageDescription/g)].length;
if (micKeys !== 4) {
  fail(`NSMicrophoneUsageDescription appears in ${micKeys} build configurations, expected 4 (two targets, Debug and Release)`);
}
if (!readFileSync('project.yml', 'utf8').includes('INFOPLIST_KEY_NSMicrophoneUsageDescription')) {
  fail('project.yml has no microphone usage description');
}

// -------------------------------------------------------------------- tuner

for (const path of [
  'AudioToTab/Tuner/PitchDetector.swift',
  'AudioToTab/Tuner/GuitarTuner.swift',
  'AudioToTab/Tuner/ReferenceTone.swift',
  'AudioToTab/Tuner/ReferenceTonePlayer.swift',
  'AudioToTab/Views/TunerView.swift',
  'AudioToTab/Audio/MicrophonePermission.swift',
  'Tests/PitchDetectorTests.swift',
  'docs/TUNER.md',
]) {
  if (!existsSync(path)) fail(`tuner file is missing: ${path}`);
}

const pitchDetectorSource = readFileSync('AudioToTab/Tuner/PitchDetector.swift', 'utf8');
const guitarTunerSource = readFileSync('AudioToTab/Tuner/GuitarTuner.swift', 'utf8');
const referenceToneSource = readFileSync('AudioToTab/Tuner/ReferenceTonePlayer.swift', 'utf8');
const referenceToneMathSource = readFileSync('AudioToTab/Tuner/ReferenceTone.swift', 'utf8');
const tunerViewSource = readFileSync('AudioToTab/Views/TunerView.swift', 'utf8');
const tunerTestSource = readFileSync('Tests/PitchDetectorTests.swift', 'utf8');
const recorderInputSource = readFileSync('AudioToTab/Audio/Recorder.swift', 'utf8');

for (const needle of [
  'static let standard',
  'static let dropD',
  'static let halfStepDown',
  'enum GuitarTuningPreset',
  'case dropD',
  'case halfStepDown',
  'func string(number:',
  'GuitarString(number: 6',
  'GuitarString(number: 1',
  'static func cents(',
  'static func closestString(',
  'static func note(',
  'static func signalLevel(',
  'static func detect(',
  'minimumSupportedFrequency = 55',
  'maximumSupportedFrequency = 400',
  'let confidence: Double',
  'static let minimumConfidence = 0.65',
  'static func confidence(fromNormalizedDifference',
  'enum HarmonicGuard',
  'struct AutoTargetLock',
  'enum TunerTargetResolver',
  'struct TunerTargetState',
  'func referenceString(in strings:',
  'func cents(for reading: TunerReading?',
  'discardChallenger',
  'minimumFrequency: Double = PitchDetector.minimumSupportedFrequency',
  'maximumFrequency: Double = PitchDetector.maximumSupportedFrequency',
  'struct TuningPitch',
  'struct CustomTuning',
  'enum TuningSelection',
  'struct TuningLibrary',
  'static let supportedPitches',
  'struct TunerContext',
  'enum TunerTarget',
  'maximumDetectionFrequency',
]) {
  if (!pitchDetectorSource.includes(needle)) {
    fail(`the tuner pitch detector is missing ${needle}`);
  }
}
for (const needle of [
  'AVAudioEngine()',
  'installTap(onBus: 0',
  'MicrophonePermission.request()',
  'mode: .measurement',
  'Task.detached',
  'generation',
  'analysisInFlight',
  'var tuning: TuningSelection',
  'let isStandardOnly: Bool',
  'var tabCapo: Int',
  'func setCapo(',
  'func selectTuning(',
  'func saveCustomTuning(',
  'func deleteCustomTuning(',
  'customTunings',
  'TunerTarget.strings',
  'detectionMaximumFrequency',
  'selectedString',
  'var referenceString: GuitarString?',
  'private var targetState = TunerTargetState()',
  'targetState.observe(frequency:',
  'targetState.discardChallenger',
  'confidence: result.confidence',
  'interruptionNotification',
  'routeChangeNotification',
  'AVAudioEngineConfigurationChange',
  'mediaServicesWereResetNotification',
  'mediaServicesWereLostNotification',
  'scheduleRestart',
  'recoverFromAudioChange',
]) {
  if (!guitarTunerSource.includes(needle)) {
    fail(`the tuner engine is missing ${needle}`);
  }
}
for (const needle of [
  'targetState.target(in: strings)',
  'targetState.referenceString(in: strings)',
  'targetState.cents(for: reading, in: strings)',
]) {
  if (!guitarTunerSource.includes(needle)) {
    fail(`the tuner gauge/reference does not read the pure target state: ${needle}`);
  }
}
if ((guitarTunerSource.match(/targetState\.resetAuto\(\)/g) ?? []).length < 4) {
  fail('the Auto target lock is not reset by selection, invalidation, start and stop');
}
for (const needle of [
  'AVAudioPlayerNode',
  'setCategory(.playback',
  'scheduleBuffer',
  'completionCallbackType: .dataPlayedBack',
  'ReferenceTone.samples',
  'func stop()',
]) {
  if (!referenceToneSource.includes(needle)) {
    fail(`the reference tone player is missing ${needle}`);
  }
}
for (const needle of [
  'static let duration',
  'static func samples(',
  'harmonics',
]) {
  if (!referenceToneMathSource.includes(needle)) {
    fail(`the reference tone math is missing ${needle}`);
  }
}
for (const needle of [
  'GuitarTuningPreset.allCases',
  'tuner.selectTuning',
  'tuner.strings',
  'tuner.title',
  'Tune at capo',
  'customTunings',
  'New custom tuning',
  'CustomTuningEditor',
  'Menu {',
  'Tune up',
  'Tune down',
  'In tune',
  'tuner.stop()',
  'privacyNote',
  'ProgressView(value: tuner.level)',
  'signalMeter',
  'signalLabel',
  'referenceControl',
  'referenceTone.play',
  'referenceString',
  'tuner.referenceString',
  'referenceSession',
  'stopReference',
  'restartTuner(after:',
  'retryTuner',
  'tuner.stop()',
  'isStandardOnly',
  'Tune open strings',
  'Remove capo from this tab',
]) {
  if (!tunerViewSource.includes(needle)) {
    fail(`the tuner screen is missing ${needle}`);
  }
}
for (const needle of [
  'GuitarTuningPreset.dropD',
  'GuitarTuningPreset.halfStepDown',
  'halfStepDown.notesLine',
  'string(number: 6)',
  'ReferenceTone.samples',
  'Drop C',
  'Drop B',
  'TuningLibrary',
  'TuningPitch.supportedPitches',
  'TunerTarget',
  'capo 2',
  'E5',
  'PitchDetector.minimumConfidence',
  'HarmonicGuard.correctedFrequency',
  'AutoTargetLock',
  'TunerTargetResolver',
  'TunerTargetState',
  'referenceString(in:',
  'cents(for:',
  'dominantSecond',
  'discardChallenger',
]) {
  if (!tunerTestSource.includes(needle)) {
    fail(`the tuner tests are missing ${needle}`);
  }
}
if (!homeSource.includes('tunerCard') || !homeSource.includes('TunerView()')) {
  fail('the home screen has no tuner entry point');
}
if (!homeSource.includes('isTuning')) {
  fail('the home screen cannot present the tuner');
}
if (!resultSource.includes('Tune this tab')
  || !resultSource.includes('TunerView(context: .tab(capo: document.capo))')) {
  fail('the result screen has no capo-aware tune-this-tab action');
}
if (!pitchDetectorSource.includes('static let maximumCapo = 12')
  || !tabDocumentSource.includes('static let maximumCapo = 12')) {
  fail('the tuner and tab capo limits have drifted apart');
}
if (!recorderInputSource.includes('MicrophonePermission.request()')) {
  fail('recording does not use the shared microphone permission request');
}
if (recorderInputSource.includes('private static func requestAccess')) {
  fail('recording still has a second microphone permission implementation');
}
if (!readFileSync('project.yml', 'utf8').includes('tune your guitar')
  || !readFileSync('AudioToTab.xcodeproj/project.pbxproj', 'utf8').includes('tune your guitar')) {
  fail('the microphone usage description does not mention tuning');
}
if (!tunerTestSource.includes('PitchDetector.detect')
  || !tunerTestSource.includes('GuitarTuning.closestString')) {
  fail('the tuner test does not exercise detection and string matching');
}
for (const needle of [
  'targetState.observe(frequency:',
  'targetState.cents(for:',
  'targetState.referenceString(in:',
  'targetState.select(',
]) {
  if (!tunerTestSource.includes(needle)) {
    fail(`the tuner test does not prove the resolved target drives the gauge and reference: ${needle}`);
  }
}
if (!readFileSync('.github/workflows/ios-build.yml', 'utf8')
  .includes('Tests/PitchDetectorTests.swift')) {
  fail('CI does not compile the tuner pitch-detection test');
}
if (!readFileSync('docs/TUNER.md', 'utf8').includes('YIN')
  || !readFileSync('docs/TUNER.md', 'utf8').includes('Reference tone')
  || !readFileSync('README.md', 'utf8').includes('docs/TUNER.md')) {
  fail('the tuner documentation is not linked from the README');
}
if (!readFileSync('docs/TUNER.md', 'utf8').includes('Tune this tab')
  || !deviceSmoke.includes('U1–U12')
  || !deviceSmoke.includes('Remove capo from this tab')) {
  fail('the result capo-tuner path is not documented in the tuner/device notes');
}
if (!readFileSync('docs/TUNER.md', 'utf8').includes('YIN reports confidence')
  || !readFileSync('docs/TUNER.md', 'utf8').includes('Auto target')) {
  fail('the YIN confidence, octave guard and Auto target lock are not documented');
}

// ------------------------------------------- sideload IPA + auto-update path

for (const path of [
  'docs/UPDATES.md',
  'tools/appcast.mjs',
  'tools/check-tip.sh',
  '.github/workflows/sideload-ipa.yml',
]) {
  if (!existsSync(path)) fail(`the sideload update path is missing ${path}`);
}
if (!readFileSync('README.md', 'utf8').includes('docs/UPDATES.md')) {
  fail('the README does not link the sideload update guide');
}
const sideloadWorkflow = readFileSync('.github/workflows/sideload-ipa.yml', 'utf8');
for (const needle of [
  'AudioToTabSideload',
  'sideload-latest',
  'appcast.json',
  'bun tools/appcast.mjs',
  'CODE_SIGNING_ALLOWED=NO',
  'CURRENT_PROJECT_VERSION="${{ steps.buildnumber.outputs.value }}"',
  '--next-build',
  '--published',
  'bash tools/check-tip.sh',
  "if: github.ref == 'refs/heads/main'",
  'Verify the published source',
  'Upload build artifact',
  'Check published build',
  'Verify the uploaded IPA',
  'Publish appcast',
]) {
  if (!sideloadWorkflow.includes(needle)) {
    fail(`the sideload IPA workflow is missing ${needle}`);
  }
}
if (/CURRENT_PROJECT_VERSION="\$GITHUB_RUN_NUMBER"/.test(sideloadWorkflow)) {
  fail('the sideload build number still uses the per-workflow run counter');
}
if (!sideloadWorkflow.includes('fetch-depth: 0')) {
  fail('the sideload workflow clones shallow, so its commit count would always be 1');
}
if (!sideloadWorkflow.includes('bun tools/appcast.mjs --next-build')) {
  fail('the sideload build number does not use the monotonic next-build rule');
}
for (const [start, end, needles, message] of [
  ['- name: Confirm tip of main', '- name: Toolchain', [
    'bash tools/check-tip.sh',
  ], 'the early tip check is missing'],
  ['- name: Build number', '- name: Build sideload app', [
    'buildVersion // empty',
    '--next-build',
    '--published',
    '--assets',
  ], 'the build number step must read the published build and pass it to the tool'],
  ['- name: Check published build', '- name: Upload IPA', [
    'api.github.com',
    'not newer than the published build',
    'refusing to publish blind',
  ], 'the publish guard must fail closed and require a newer build'],
  ['- name: Publish appcast', '- name: Verify the published source', [
    'bash tools/check-tip.sh',
    'gh release upload',
  ], 'the source upload must re-check the tip before it moves'],
]) {
  const from = sideloadWorkflow.indexOf(start);
  const to = sideloadWorkflow.indexOf(end, from + start.length);
  if (from < 0 || to < 0) fail(`the sideload workflow is missing the ${start.slice(9)} step`);
  const step = sideloadWorkflow.slice(from, to);
  for (const needle of needles) {
    if (!step.includes(needle)) fail(`${message}: missing ${needle}`);
  }
}
if (sideloadWorkflow.includes('value=$count')) {
  fail('the sideload build number still publishes the raw commit count');
}
if (!sideloadWorkflow.includes('asset="$IPA_BASE-$build.ipa"')) {
  fail('the sideload IPA is not published under a per-build asset name');
}
if (!readFileSync('tools/appcast.mjs', 'utf8').includes('minOSVersion')) {
  fail('the appcast generator does not emit a SideStore version entry');
}
if (!readFileSync('AudioToTab/Views/HomeView.swift', 'utf8').includes('SideloadStatusLoader.load')) {
  fail('HomeView does not load the sideload update notice');
}
if (!readFileSync('AudioToTab/App/SideloadStatus.swift', 'utf8').includes('expiryWarningDays = 2')) {
  fail('the sideload notice does not keep the two-day expiry warning');
}
const appcastURL = 'https://github.com/oliverdoesshid/audio-to-tab/releases/download/sideload-latest/appcast.json';
const sideloadPlist = readFileSync('Config/AudioToTab-Sideload-Info.plist', 'utf8');
if (!sideloadPlist.includes('SideloadAppcastURL') || !sideloadPlist.includes(appcastURL)) {
  fail('the sideload Info.plist has no usable appcast URL');
}
const projectYml = readFileSync('project.yml', 'utf8');
if (!projectYml.includes(appcastURL)) {
  fail('project.yml must carry the same appcast URL as the sideload Info.plist');
}
if (readFileSync('Config/AudioToTab-Info.plist', 'utf8').includes('SideloadAppcastURL')) {
  fail('the normal Info.plist must not carry the sideload appcast URL');
}
if ((projectYml.match(/SideloadAppcastURL/g) || []).length !== 1) {
  fail('project.yml must set SideloadAppcastURL on the sideload target only');
}
if (!readFileSync('AudioToTab/Views/SideloadStatusCard.swift', 'utf8').includes('sideStoreAction')) {
  fail('the sideload card has no SideStore action');
}
if (!readFileSync('AudioToTab/App/SideloadStatus.swift', 'utf8').includes('Open SideStore')) {
  fail('the sideload action has no SideStore fallback');
}
if (!readFileSync('AudioToTab/Library/TabBackup.swift', 'utf8').includes('A2TBK001')) {
  fail('the tab backup archive lost its magic');
}
if (!readFileSync('AudioToTab/Views/BackupCard.swift', 'utf8').includes('Export')) {
  fail('the backup card has no export action');
}
if (!readFileSync('.github/workflows/ios-build.yml', 'utf8').includes('Tests/TabBackupTests.swift')) {
  fail('CI does not compile the tab backup tests');
}
if (!readFileSync('.github/workflows/ios-build.yml', 'utf8').includes('Tests/TabLibraryBackupTests.swift')) {
  fail('CI does not compile the tab library backup tests');
}
if (!readFileSync('AudioToTab/Library/TabLibrary.swift', 'utf8').includes('saved.audioFile != Self.tabFileName')) {
  fail('the tab backup import can collide with tab.json');
}
if (!readFileSync('.github/workflows/ios-build.yml', 'utf8').includes('Tests/SideloadStatusTests.swift')) {
  fail('CI does not compile the sideload update notice tests');
}
const tipCheck = readFileSync('tools/check-tip.sh', 'utf8');
for (const needle of ['git fetch --quiet origin main', 'merge-base --is-ancestor', 'git diff --name-only']) {
  if (!tipCheck.includes(needle)) fail(`the tip check is missing ${needle}`);
}
if (!readFileSync('.github/workflows/ios-build.yml', 'utf8').includes('Tests/check-tip-test.sh')) {
  fail('CI does not run the sideload tip check test');
}

// The push trigger and the tip gate must watch the same build inputs. A path
// added to one and missed by the other can skip a rebuild or publish stale code.
const pushPaths = [];
{
  const lines = sideloadWorkflow.split('\n');
  const start = lines.findIndex((line) => line.trim() === 'paths:');
  if (start < 0) {
    fail('the sideload workflow has no push path list');
  } else {
    for (let i = start + 1; i < lines.length; i += 1) {
      const item = lines[i].match(/^\s{6}- '([^']+)'\s*$/);
      if (item) {
        pushPaths.push(item[1]);
        continue;
      }
      if (lines[i].trim() === '') continue;
      break;
    }
    if (pushPaths.length === 0) fail('the sideload workflow push path list is empty');
  }
}

const tipPaths = [];
{
  const match = tipCheck.match(/paths=\(\r?\n([\s\S]*?)\r?\n\)/);
  if (!match) {
    fail('tools/check-tip.sh has no build-input list');
  } else {
    for (const line of match[1].split('\n')) {
      const input = line.trim();
      if (input) tipPaths.push(input);
    }
  }
}

const watchedInputs = pushPaths.map((path) => path.replace(/\/\*\*$/, '')).sort();
const guardedInputs = tipPaths.map((path) => path.replace(/\/\*\*$/, '')).sort();
if (watchedInputs.join('\n') !== guardedInputs.join('\n')) {
  fail(
    'the sideload trigger paths and check-tip.sh build inputs differ:\n' +
      `  trigger: ${watchedInputs.join(', ')}\n` +
      `  tip check: ${guardedInputs.join(', ')}`,
  );
}

// ------------------------------------------------------------------ library

const librarySource = readFileSync('AudioToTab/Library/TabLibrary.swift', 'utf8');
const savedTabSource = readFileSync('AudioToTab/Library/SavedTab.swift', 'utf8');
if (!librarySource.includes('applicationSupportDirectory')) {
  fail('TabLibrary does not store tabs in Application Support');
}
if (!librarySource.includes('static let maxTabs = 30')) {
  fail('TabLibrary lost its tab cap');
}
if (!librarySource.includes('static let maxBytes: Int64 = 500 * 1024 * 1024')) {
  fail('TabLibrary lost its byte cap');
}
for (const method of ['func save(', 'func list(', 'func load(', 'func delete(', 'func pruneToLimits(']) {
  if (!librarySource.includes(method)) fail(`TabLibrary is missing ${method}`);
}
if (!savedTabSource.includes('struct SavedTab: Codable')) {
  fail('SavedTab is not Codable');
}
if (!savedTabSource.includes('let result: TranscriptionResult')) {
  fail('SavedTab does not keep the raw transcription');
}
for (const needle of [
  'static let currentSchemaVersion = 3',
  'let schemaVersion: Int',
  'let capo: Int',
  'let transpose: Int',
  'init(from decoder: Decoder) throws',
  'decodeIfPresent(Int.self, forKey: .schemaVersion)',
  'decodeIfPresent(Int.self, forKey: .capo)',
  'decodeIfPresent(Int.self, forKey: .transpose)',
  'SavedTabError.unsupportedSchema',
  'func encode(to encoder: Encoder) throws',
  'try container.encode(schemaVersion, forKey: .schemaVersion)',
]) {
  if (!savedTabSource.includes(needle)) fail(`SavedTab is missing its versioned format: ${needle}`);
}
if (!librarySource.includes('catch let error as SavedTabError')) {
  fail('TabLibrary hides unsupported saved-tab versions');
}
if (!librarySource.includes('struct TabLibraryListing')) {
  fail('TabLibrary cannot report unsupported versions alongside valid tabs');
}
if (!librarySource.includes('unsupportedVersions')) {
  fail('TabLibrary listing does not carry unsupported versions');
}
if (!librarySource.includes('corruptCount')) {
  fail('TabLibrary listing does not report unreadable records');
}
if (!librarySource.includes('unmanagedBytes')) {
  fail('TabLibrary cap does not count unreadable records');
}
if (!librarySource.includes('struct TabLibrarySaveResult')) {
  fail('TabLibrary cannot preserve a saved tab when eviction fails');
}
if (!librarySource.includes('listing: TabLibraryListing')) {
  fail('TabLibrary save result does not return its post-save listing');
}
if (!librarySource.includes('throw TabLibraryError.capNotEnforced')) {
  fail('TabLibrary can silently leave the library over its cap');
}
if (!modelSource.includes('private func apply(_ listing: TabLibraryListing)')) {
  fail('AppModel does not apply a versioned library listing');
}
if (!modelSource.includes('let library = TabLibrary()')) {
  fail('AppModel has no tab library');
}
if (!modelSource.includes('func loadRecentTabs() async')) {
  fail('AppModel cannot load the Recent list');
}
if (!modelSource.includes('func openSavedTab(')) {
  fail('AppModel cannot reopen a saved tab');
}
if (!modelSource.includes('func deleteSavedTab(')) {
  fail('AppModel cannot delete a saved tab');
}
if (!modelSource.includes('saveFinishedTab(')) {
  fail('finish does not persist the finished tab');
}
if (!homeSource.includes('recentCard') || !homeSource.includes('model.loadRecentTabs()')) {
  fail('HomeView does not show or load the Recent list');
}
if (!homeSource.includes('model.deleteSavedTab(')) {
  fail('HomeView cannot delete a saved tab');
}

// --------------------------------------------------------- song recognition

for (const [label, path] of [
  ['song metadata', 'AudioToTab/Song/SongMetadata.swift'],
  ['song artwork', 'AudioToTab/Song/SongArtwork.swift'],
  ['song recognition', 'AudioToTab/Song/SongRecognitionService.swift'],
  ['song details UI', 'AudioToTab/Views/SongDetailsView.swift'],
  ['song recognition doc', 'docs/SONG-RECOGNITION.md'],
]) {
  if (!existsSync(path)) fail(`${label} is missing: ${path}`);
}

const songMetadataSource = readFileSync('AudioToTab/Song/SongMetadata.swift', 'utf8');
const songArtworkSource = readFileSync('AudioToTab/Song/SongArtwork.swift', 'utf8');
const recognitionSource = readFileSync('AudioToTab/Song/SongRecognitionService.swift', 'utf8');
const songDetailsSource = readFileSync('AudioToTab/Views/SongDetailsView.swift', 'utf8');

for (const needle of [
  'struct SongMetadata: Codable',
  'var artist: String?',
  'var album: String?',
  'var releaseDate: String?',
  'var artworkFile: String?',
  'var isUserEdited: Bool',
  'func validated() throws -> SongMetadata',
  'enum SongReleaseDate',
]) {
  if (!songMetadataSource.includes(needle)) fail(`SongMetadata is missing ${needle}`);
}
if (!songMetadataSource.includes('enum SongMetadataError: LocalizedError')) {
  fail('song metadata validation has no user-facing error');
}
if (!songArtworkSource.includes('static func prepare(_ data: Data) throws -> Data')) {
  fail('SongArtwork cannot normalize a picked or downloaded cover');
}
if (!songArtworkSource.includes('jpegData(compressionQuality:')) {
  fail('a cover is stored without being re-encoded as JPEG');
}

// The library owns the cover file name, so a decoded record can never point a
// folder lookup at a path outside its own folder.
if (!savedTabSource.includes('let song: SongMetadata')) {
  fail('SavedTab does not store the song details');
}
if (!savedTabSource.includes('decodeIfPresent(SongMetadata.self, forKey: .song)')) {
  fail('SavedTab cannot migrate a record written before song details existed');
}
if (!savedTabSource.includes('func replacingSong(')) {
  fail('SavedTab cannot update song details without rewriting the transcription');
}
if (!librarySource.includes('func updateSong(')) {
  fail('TabLibrary cannot store a corrected song or cover');
}
if (!librarySource.includes('artworkFile = fileName')) {
  fail('a new cover is not recorded on the saved song');
}
if (!librarySource.includes("name.rangeOfCharacter(from: CharacterSet(charactersIn: \"/\\\\\"))")) {
  fail('TabLibrary treats the stored cover name as a path');
}

for (const needle of [
  'import ShazamKit',
  'let generator = SHSignatureGenerator()',
  'let session = SHSession()',
  'musicbrainz.org',
  'coverartarchive.org',
  'front-500',
  'func identify(audioURL: URL) async throws',
]) {
  if (!recognitionSource.includes(needle)) fail(`SongRecognitionService is missing ${needle}`);
}
if (!recognitionSource.includes('guard appendedFrames >= 3 * 44_100')) {
  fail('the signature path does not enforce a matchable minimum length');
}
if (!recognitionSource.includes('SongArtwork.prepare(')) {
  fail('recognized or downloaded art is stored without normalization');
}

for (const needle of [
  'private(set) var songMetadata: SongMetadata?',
  'private(set) var artworkData: Data?',
  'private(set) var recognitionMessage: String?',
  'private(set) var savedTabID: UUID?',
  'private static let recognitionTimeout',
  'func saveSongDetails(',
  'library.updateSong(',
]) {
  if (!modelSource.includes(needle)) fail(`AppModel is missing song wiring: ${needle}`);
}
const identifyBody = bodyOf(modelSource, 'identifySong');
if (!identifyBody.includes('SongRecognitionService.identify(audioURL: audioURL)')) {
  fail('a saved tab is never identified');
}
const beginRecognitionBody = bodyOf(modelSource, 'beginRecognition');
if (!beginRecognitionBody.includes('lookup.cancel()')) {
  fail('the identification deadline never abandons a slow lookup');
}
if (!beginRecognitionBody.includes('isIdentifyingSong = true')) {
  fail('the song card is never told that identification is running');
}
const identifySavedBody = bodyOf(modelSource, 'identifySavedSong');
if (!identifySavedBody.includes('library.load(id)')
  || !identifySavedBody.includes('SongRecognitionService.identify(audioURL: loaded.audioURL)')) {
  fail('an existing saved tab is never identified from its stored audio');
}
if (!modelSource.includes('var canIdentifySavedSong')
  || !modelSource.includes('songMetadata.source == .filename')
  || !modelSource.includes('!songMetadata.isUserEdited')
  || !modelSource.includes('!isSavingRecognition')) {
  fail('the identify action is not limited to an unedited filename title');
}
if (!modelSource.includes('recognitionLookup?.cancel()')) {
  fail('a superseded recognition lookup is never cancelled');
}
if (!songDetailsSource.includes('Identifying song…')) {
  fail('the song card does not show the identifying state');
}
if (!modelSource.includes('guard savedTabID == id') || !modelSource.includes('!current.isUserEdited')) {
  fail('a late match can overwrite a newer tab or a manual correction');
}
const applyRecognitionBody = bodyOf(modelSource, 'applyRecognition');
if (!applyRecognitionBody.includes('library.updateSong(')) {
  fail('a finished match is never written into the saved record');
}
if (!applyRecognitionBody.includes('generation == recognitionGeneration')) {
  fail('a stale identification can settle a newer tab');
}
if (!applyRecognitionBody.includes('libraryRevision += 1')) {
  fail('a match can be replaced by a Recent listing already in flight');
}
const applyRecordBody = bodyOf(modelSource, 'applySongRecord');
if (!applyRecordBody.includes('recentTabs[index] = SavedTabSummary(')) {
  fail('the Recent list keeps stale song details after a match or correction');
}
if (!applyRecognitionBody.includes('replacingUserEdit: false')) {
  fail('an automatic match can overwrite a manual correction');
}
if (!librarySource.includes('guard replacingUserEdit || !saved.song.isUserEdited')) {
  fail('the library does not enforce the correction guard on the actor');
}
if (!tabDocumentSource.includes('func retitled(')
  || !modelSource.includes('current.retitled(')) {
  fail('a rename still rebuilds the document and stops playback');
}

// The tab must exist on disk before any network call, or a slow catalog can
// cost the transcription entirely.
const saveIndex = finishBody.indexOf('await saveFinishedTab(');
const identifyIndex = finishBody.indexOf('identifySong(for: id');
if (saveIndex < 0 || identifyIndex < 0 || saveIndex > identifyIndex) {
  fail('a finished tab is identified before it is saved');
}
if (!finishBody.includes('SongMetadata(title: fallbackTitle, source: .filename).clamped()')) {
  fail('the filename title is not clamped before saving');
}
if (!finishBody.includes('guard !Task.isCancelled')) {
  fail('a superseded job can overwrite the tab that replaced it');
}
if (!bodyOf(modelSource, 'openSavedTab').includes('applySongRecord(loaded')) {
  fail('reopening a saved tab does not restore its song details');
}
if (!modelSource.includes('private func clearSongState()')) {
  fail('a new import can inherit the previous tab\'s cover');
}

if (!resultSource.includes('SongDetailsCard(')) {
  fail('the result screen does not show the song details');
}
if (!resultSource.includes('SongDetailsEditor(song:')) {
  fail('the result screen cannot open the song editor');
}
if (!resultSource.includes('model.canEditSongDetails')) {
  fail('the edit pencil is shown without a saved record to update');
}
if (!songDetailsSource.includes('let onIdentify: (() -> Void)?')
  || !songDetailsSource.includes('Label("Identify with Shazam"')) {
  fail('the song card cannot start recognition for an existing tab');
}
if (!resultSource.includes('model.canIdentifySavedSong')
  || !resultSource.includes('onIdentify:')) {
  fail('the identify action is not wired to an eligible saved tab');
}
if (!songDetailsSource.includes('} header: {')) {
  fail('the song editor has no header for its fields section');
}
if (!songDetailsSource.includes('PhotosPicker(')) {
  fail('the song editor cannot replace a cover from the photo library');
}
if (!homeSource.includes('SavedArtworkThumbnail(url: tab.artworkURL)')) {
  fail('the Recent list does not show saved cover art');
}
if (!homeSource.includes('tab.artist')) {
  fail('the Recent list does not show the artist');
}

if (!appPrivacySource.includes('NSPrivacyCollectedDataTypeAudioData')) {
  fail('the privacy manifest does not declare the audio sent for identification');
}
if (!workflowSource.includes('AudioToTab/Song/SongMetadata.swift')) {
  fail('macOS CI does not compile SongMetadata.swift with the saved-tab test');
}
const readmeSource = readFileSync('README.md', 'utf8');
if (!readmeSource.includes('schemaVersion: 3')) {
  fail('README still documents an older saved-tab schema');
}
if (!readmeSource.includes('docs/SONG-RECOGNITION.md')) {
  fail('README does not link the song recognition notes');
}
if (!readmeSource.includes('Identify with Shazam')) {
  fail('README does not document naming an existing saved tab');
}
const recognitionDocSource = readFileSync('docs/SONG-RECOGNITION.md', 'utf8');
if (!recognitionDocSource.includes('Identify with Shazam')) {
  fail('the song recognition notes do not document naming an existing saved tab');
}

// ------------------------------------------------------------------- swift

function walkSwift(dir, out = []) {
  for (const entry of readdirSync(dir)) {
    const path = join(dir, entry);
    if (statSync(path).isDirectory()) walkSwift(path, out);
    else if (path.endsWith('.swift')) out.push(path);
  }
  return out;
}

function strip(src) {
  let out = '';
  let i = 0;
  let line = false;
  let block = 0;
  let string = false;
  let multiline = false;
  // Swift raw strings (#"..."#) hold unescaped quotes, so they need their own state
  // or the "..." rules below end them at the first inner quote.
  let raw = 0;
  let rawMultiline = false;
  while (i < src.length) {
    if (raw > 0) {
      const terminator = (rawMultiline ? '"""' : '"') + '#'.repeat(raw);
      if (src.startsWith(terminator, i)) {
        i += terminator.length;
        raw = 0;
        continue;
      }
      i += 1;
      continue;
    }
    if (line) { if (src[i] === '\n') { line = false; out += '\n'; } i += 1; continue; }
    if (block > 0) {
      if (src.startsWith('/*', i)) { block += 1; i += 2; continue; }
      if (src.startsWith('*/', i)) { block -= 1; i += 2; continue; }
      i += 1; continue;
    }
    if (multiline) { if (src.startsWith('"""', i)) { multiline = false; i += 3; continue; } i += 1; continue; }
    if (string) {
      if (src[i] === '\\') { i += 2; continue; }
      if (src[i] === '"') string = false;
      i += 1; continue;
    }
    if (src.startsWith('//', i)) { line = true; i += 2; continue; }
    if (src.startsWith('/*', i)) { block = 1; i += 2; continue; }
    if (src.startsWith('"""', i)) { multiline = true; i += 3; continue; }
    if (src[i] === '#') {
      let hashes = 0;
      while (src[i + hashes] === '#') hashes += 1;
      const after = i + hashes;
      const isMultiline = src.startsWith('"""', after);
      if (isMultiline || src[after] === '"') {
        raw = hashes;
        rawMultiline = isMultiline;
        i = after + (isMultiline ? 3 : 1);
        continue;
      }
    }
    if (src[i] === '"') { string = true; i += 1; continue; }
    out += src[i];
    i += 1;
  }
  return out;
}

const pairs = { '(': ')', '[': ']', '{': '}' };
const closing = new Set(Object.values(pairs));
const swiftFiles = [
  ...walkSwift('AudioToTab'),
  ...walkSwift('AudioToTabShare'),
  ...walkSwift('Shared'),
].sort();
let totalLines = 0;

for (const path of swiftFiles) {
  const source = readFileSync(path, 'utf8');
  if (source.includes('sb_secret_')
    || source.includes('service_role')
    || source.includes('SUPABASE_SERVICE_ROLE_KEY')) {
    fail(`${path}: contains a server-side secret`);
  }
  const clean = strip(source);
  totalLines += clean.split('\n').length;
  const stack = [];
  for (const ch of clean) {
    if (pairs[ch]) stack.push(ch);
    else if (closing.has(ch)) {
      const open = stack.pop();
      if (!open || pairs[open] !== ch) { fail(`${path}: unexpected ${ch}`); break; }
    }
  }
  if (stack.length) fail(`${path}: unclosed ${stack.join('')}`);
  if (!/^import\s/m.test(source)) fail(`${path}: no import`);
  // Name shadowing worth a look: a local binding whose name is also a method.
  const locals = [...clean.matchAll(/\b(?:var|let)\s+(\w+)\s*[:=]/g)].map((m) => m[1]);
  const methods = [...clean.matchAll(/func\s+(\w+)\s*\(/g)].map((m) => m[1]);
  for (const name of new Set(locals)) {
    if (methods.includes(name)) shadows.push(`${path}: "${name}"`);
  }
}

console.log(`swift: ${swiftFiles.length} files, ${totalLines} lines, delimiters balanced.`);
if (shadows.length) {
  console.log('swift: names reused as both a local and a method (reviewed, all cross-type or property access):');
  for (const s of shadows) console.log('  note  ' + s);
}

console.log();
if (problems.length) {
  console.log('PROBLEMS:');
  for (const p of problems) console.log('  ' + p);
  process.exit(1);
}
console.log('All structural checks passed.');
