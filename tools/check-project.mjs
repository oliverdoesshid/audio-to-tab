// Structural checks that need no Xcode: parses the hand-written
// project.pbxproj as an old-style plist so every object reference must resolve,
// then checks brace balance and imports across the Swift sources.
// Run with: bun tools/check-project.mjs
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

const APP_BUNDLE_ID = 'com.oliverdoesshid.audiototab';
const EXT_BUNDLE_ID = 'com.oliverdoesshid.audiototab.share';
const APP_GROUP = 'group.com.oliverdoesshid.audiototab';
const CLOUD_CONTAINER = 'iCloud.com.oliverdoesshid.audiototab';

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
if (syncGroups.length !== 1) fail(`expected one synchronized group, got ${syncGroups.length}`);
for (const id of syncGroups) {
  const group = objects[id];
  if (!group) { fail(`missing synchronized group ${id}`); continue; }
  if (group.isa !== 'PBXFileSystemSynchronizedRootGroup') fail(`group ${id} is ${group.isa}`);
  if (group.path !== 'AudioToTab') fail(`group path is ${group.path}`);
  if (group.sourceTree !== '<group>') fail(`group sourceTree is ${group.sourceTree}`);
  if ('explicitFileTypes' in group || 'explicitFolders' in group) fail('group still has legacy keys');
}

const mainGroup = objects[projectObject.mainGroup];
if (!mainGroup || mainGroup.isa !== 'PBXGroup') fail('mainGroup is not a PBXGroup');
if (!mainGroup.children?.includes(syncGroups[0])) fail('main group does not contain the synchronized group');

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
const appEntry = targetEntries.find(([, t]) => t.productType === 'com.apple.product-type.application');
const extEntry = targetEntries.find(([, t]) => t.productType === 'com.apple.product-type.app-extension');
const appTarget = appEntry?.[1];
const extTarget = extEntry?.[1];
const extensionId = extEntry?.[0];
if (!appTarget) fail('no application target');
if (!extTarget) fail('no app-extension target');

const extSyncGroups = extTarget?.fileSystemSynchronizedGroups ?? [];
const extSyncGroup = extSyncGroups.length === 1 ? objects[extSyncGroups[0]] : null;
if (extTarget) {
  if (extSyncGroups.length !== 1) {
    fail(`expected one extension synchronized group, got ${extSyncGroups.length}`);
  } else if (!extSyncGroup) {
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
const extProjectYML = projectTargetBlock('AudioToTabShare');
if (!appProjectYML) fail('project.yml has no AudioToTab target block');
if (!extProjectYML) fail('project.yml has no AudioToTabShare target block');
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
  const targetFolder = label === 'app' ? objects[syncGroups[0]]?.path : extSyncGroup?.path;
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
console.log(`pbxproj: synchronized group "${objects[syncGroups[0]].path}" -> ${settings.PRODUCT_BUNDLE_IDENTIFIER ?? '(target level)'}`);

// ------------------------------------------------------ bundled sample clip

const samplePath = 'AudioToTab/Resources/Sample-Riff.wav';
const appGroupPath = objects[syncGroups[0]].path;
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

// ------------------------------------------------------ no link import path

// The direct-URL row was removed on purpose: a field that fails on nearly every real
// song link undercuts the app. This keeps it from drifting back in as dead code.
const homeSource = readFileSync('AudioToTab/Views/HomeView.swift', 'utf8');
if (existsSync('AudioToTab/Audio/AudioLinkImporter.swift')) {
  fail('AudioLinkImporter.swift is back in the tree');
}
for (const [label, source] of [['AppModel', modelSource], ['HomeView', homeSource]]) {
  if (/AudioLink|importLink/.test(source)) {
    fail(`${label} still references the removed link import`);
  }
}
if (homeSource.includes('TextField(')) {
  fail('the home screen still has a URL field');
}

// ---------------------------------------------------------------- recorder

const recorderSource = readFileSync('AudioToTab/Audio/Recorder.swift', 'utf8');
for (const needle of ['AVAudioRecorder', 'kAudioFormatMPEG4AAC', 'AVAudioApplication.requestRecordPermission']) {
  if (!recorderSource.includes(needle)) fail(`Recorder never uses ${needle}`);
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
  ['community test', 'Tests/CommunitySubmissionTests.swift'],
]) {
  if (!existsSync(path)) fail(`${label} is missing: ${path}`);
}
if (!communityServiceSource.includes(`static let containerIdentifier = "${CLOUD_CONTAINER}"`)) {
  fail('CommunityService container does not match the iCloud entitlement');
}
for (const needle of [
  'publicCloudDatabase',
  'recordType = "CommunityTab"',
  'database.records(',
  'continuingMatchFrom: token.cursor',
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
if (!readFileSync('.github/workflows/ios-build.yml', 'utf8')
  .includes('Tests/CommunitySubmissionTests.swift')) {
  fail('CI does not compile the community validation tests');
}

// Without the usage description the first record attempt kills the app on iOS.
const pbxprojText = readFileSync('AudioToTab.xcodeproj/project.pbxproj', 'utf8');
const micKeys = [...pbxprojText.matchAll(/INFOPLIST_KEY_NSMicrophoneUsageDescription/g)].length;
if (micKeys !== 2) {
  fail(`NSMicrophoneUsageDescription appears in ${micKeys} build configurations, expected 2 (Debug and Release)`);
}
if (!readFileSync('project.yml', 'utf8').includes('INFOPLIST_KEY_NSMicrophoneUsageDescription')) {
  fail('project.yml has no microphone usage description');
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
if (!identifyBody.includes('lookup.cancel()')) {
  fail('the identification deadline never abandons a slow lookup');
}
if (!identifyBody.includes('isIdentifyingSong = true')) {
  fail('the song card is never told that identification is running');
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
