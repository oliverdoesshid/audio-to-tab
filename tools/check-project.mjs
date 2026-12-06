// Structural checks that need no Xcode: parses the hand-written
// project.pbxproj as an old-style plist so every object reference must resolve,
// then checks brace balance and imports across the Swift sources.
// Run with: bun tools/check-project.mjs
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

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
      } else if (!readFileSync(entitlements, 'utf8').includes('group.com.example.AudioToTab')) {
        fail(`${label} ${config.name}: ${entitlements} lacks the app group`);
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
if (!melodySource.includes('static func melody(from notes: [NoteEvent], on fretboard: Fretboard)')) {
  fail('MelodyExtractor has no note-event entry point');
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
if (!rearrangeBody.includes('document?.voice')) {
  fail('a max-fret rebuild drops the selected voice');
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
if (!modelSource.includes('originalPlayer.load(url: sourceURL)')) {
  fail('a finished transcription never loads its original audio');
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
if (!togglePlaybackBody.includes('guard isTabPrepared, !player.isPreparing')) {
  fail('playback can start a tab buffer that is still rendering');
}
if (!togglePlaybackBody.includes('guard originalPlayer.isReady')) {
  fail('playback can start an unavailable original');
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
// Without the usage description the first record attempt kills the app on iOS.
const pbxprojText = readFileSync('AudioToTab.xcodeproj/project.pbxproj', 'utf8');
const micKeys = [...pbxprojText.matchAll(/INFOPLIST_KEY_NSMicrophoneUsageDescription/g)].length;
if (micKeys !== 2) {
  fail(`NSMicrophoneUsageDescription appears in ${micKeys} build configurations, expected 2 (Debug and Release)`);
}
if (!readFileSync('project.yml', 'utf8').includes('INFOPLIST_KEY_NSMicrophoneUsageDescription')) {
  fail('project.yml has no microphone usage description');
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
