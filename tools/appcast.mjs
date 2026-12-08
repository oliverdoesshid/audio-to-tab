#!/usr/bin/env bun
// Builds the SideStore/AltStore source JSON that points at the rolling sideload
// release. SideStore downloads the unsigned IPA and re-signs it with the
// phone's own Apple ID, so no certificate ever enters CI.
//
// The document is generated from the release's real version, build number,
// size and digest; pointing it at a missing or malformed asset would make the
// source silently unusable, so every field is validated before it is written.
//
// Run: bun tools/appcast.mjs --self-test
//      bun tools/appcast.mjs --version 1.0 --build 42 --size 1234 \
//        --sha256 <64 hex> --download-url <https .ipa> --out appcast.json
import { writeFileSync } from 'node:fs';

const USAGE = `Usage: bun tools/appcast.mjs [--self-test] --version V --build N --size BYTES
       --sha256 HEX --download-url HTTPS_IPA_URL --out PATH
       [--bundle-id ID] [--min-os 17.0] [--date ISO8601] [--icon-url URL]
       [--name NAME] [--developer NAME] [--subtitle TEXT] [--description TEXT]
       [--source-id ID] [--tint #RRGGBB]`;

const DEFAULTS = {
  bundleId: 'com.oliverdoesshid.audiototab.sideload',
  name: 'Audio to Tab',
  developer: 'Oliver',
  subtitle: 'On-device tab transcription',
  description:
    'Records or imports a riff and turns it into guitar tab on the device. ' +
    'This sideload build carries no App Group or iCloud entitlements, so ' +
    'SideStore can sign it with a free Apple ID.',
  sourceId: 'com.oliverdoesshid.audiototab.source',
  tint: '#E08A3C',
  minOS: '17.0',
};

export class AppcastError extends Error {}

function fail(message) {
  throw new AppcastError(message);
}

function check(condition, message) {
  if (!condition) fail(message);
}

export function buildSourceDocument({
  version,
  build,
  size,
  sha256,
  downloadURL,
  date,
  iconURL,
  bundleId = DEFAULTS.bundleId,
  name = DEFAULTS.name,
  developer = DEFAULTS.developer,
  subtitle = DEFAULTS.subtitle,
  description = DEFAULTS.description,
  sourceId = DEFAULTS.sourceId,
  tint = DEFAULTS.tint,
  minOS = DEFAULTS.minOS,
}) {
  check(typeof version === 'string' && /^\d+(\.\d+){0,2}$/.test(version),
    `version must be dotted digits, got ${JSON.stringify(version)}`);
  check(typeof build === 'string' && /^\d+$/.test(build),
    `build must be a positive integer string, got ${JSON.stringify(build)}`);
  check(Number.isSafeInteger(size) && size > 0,
    `size must be a positive integer, got ${JSON.stringify(size)}`);
  check(typeof sha256 === 'string' && /^[0-9a-f]{64}$/.test(sha256),
    `sha256 must be 64 lowercase hex characters, got ${JSON.stringify(sha256)}`);
  check(typeof minOS === 'string' && /^\d+(\.\d+){1,2}$/.test(minOS),
    `minOS must be a dotted version, got ${JSON.stringify(minOS)}`);

  let ipa;
  try {
    ipa = new URL(downloadURL);
  } catch {
    fail(`downloadURL must be an absolute URL, got ${JSON.stringify(downloadURL)}`);
  }
  check(ipa.protocol === 'https:', 'downloadURL must use https');
  check(ipa.pathname.endsWith('.ipa'), 'downloadURL must point at an .ipa file');

  let icon;
  try {
    icon = new URL(iconURL);
  } catch {
    fail(`iconURL must be an absolute URL, got ${JSON.stringify(iconURL)}`);
  }
  check(icon.protocol === 'https:', 'iconURL must use https');

  const created = new Date(date);
  check(!Number.isNaN(created.getTime()), `date must be ISO8601, got ${JSON.stringify(date)}`);
  check(typeof bundleId === 'string' && /^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$/.test(bundleId),
    `bundleIdentifier is malformed: ${JSON.stringify(bundleId)}`);
  check(/^#[0-9A-Fa-f]{6}$/.test(tint), `tintColor must be #RRGGBB, got ${JSON.stringify(tint)}`);
  for (const [key, value] of Object.entries({ name, developer, subtitle, description, sourceId })) {
    check(typeof value === 'string' && value.trim().length > 0, `${key} must be non-empty`);
  }

  return {
    name,
    identifier: sourceId,
    subtitle,
    description,
    iconURL: iconURL,
    tintColor: tint,
    apps: [
      {
        name,
        bundleIdentifier: bundleId,
        developerName: developer,
        subtitle,
        localizedDescription: description,
        iconURL: iconURL,
        tintColor: tint,
        category: 'music',
        versions: [
          {
            version,
            buildVersion: build,
            date: created.toISOString(),
            downloadURL,
            size,
            minOSVersion: minOS,
            sha256,
          },
        ],
      },
    ],
  };
}

function parseArgs(argv) {
  const args = {};
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (!token.startsWith('--')) fail(`unexpected argument ${JSON.stringify(token)}`);
    const key = token.slice(2);
    if (key === 'self-test') {
      args.selfTest = true;
      continue;
    }
    const value = argv[index + 1];
    if (value === undefined || value.startsWith('--')) fail(`--${key} needs a value`);
    args[key] = value;
    index += 1;
  }
  return args;
}

function selfTest() {
  const base = {
    version: '1.0',
    build: '42',
    size: 1_048_576,
    sha256: 'a'.repeat(64),
    downloadURL: 'https://github.com/owner/repo/releases/download/sideload-latest/AudioToTabSideload.ipa',
    date: '2026-12-08T20:00:00Z',
    iconURL: 'https://raw.githubusercontent.com/owner/repo/main/AppIcon-1024.png',
  };

  const doc = buildSourceDocument(base);
  check(doc.apps.length === 1, 'the source must list one app');
  const app = doc.apps[0];
  check(app.bundleIdentifier === DEFAULTS.bundleId, 'the app bundle id must default to the sideload target');
  check(app.versions[0].version === '1.0', 'the version must be carried through');
  check(app.versions[0].buildVersion === '42', 'the build number must be carried through');
  check(app.versions[0].downloadURL === base.downloadURL, 'the IPA URL must be carried through');
  check(app.versions[0].size === base.size, 'the asset size must be carried through');
  check(app.versions[0].minOSVersion === '17.0', 'the minimum OS must default to the app floor');
  check(app.versions[0].date === '2026-12-08T20:00:00.000Z', 'the date must round-trip as ISO8601');
  check(doc.identifier === DEFAULTS.sourceId, 'the source needs a stable identifier');
  check(JSON.stringify(JSON.parse(JSON.stringify(doc))) === JSON.stringify(doc),
    'the document must survive a JSON round-trip');

  const rejected = [
    [{ ...base, version: 'v1.0' }, 'a non-numeric version'],
    [{ ...base, version: '1.0.0.1' }, 'a four-part version'],
    [{ ...base, build: '0x2a' }, 'a non-decimal build'],
    [{ ...base, size: 0 }, 'a zero-byte asset'],
    [{ ...base, size: 3.5 }, 'a fractional size'],
    [{ ...base, sha256: 'A'.repeat(64) }, 'an uppercase digest'],
    [{ ...base, downloadURL: 'http://example.com/app.ipa' }, 'a plain-HTTP download'],
    [{ ...base, downloadURL: 'https://example.com/app.zip' }, 'a non-IPA download'],
    [{ ...base, date: 'yesterday' }, 'an unparseable date'],
    [{ ...base, iconURL: 'http://example.com/icon.png' }, 'a plain-HTTP icon'],
    [{ ...base, minOS: '17' }, 'a single-number minimum OS'],
    [{ ...base, bundleId: 'audiototab' }, 'a bundle id without a namespace'],
    [{ ...base, tint: 'orange' }, 'a non-hex tint'],
  ];
  for (const [input, label] of rejected) {
    let threw = false;
    try {
      buildSourceDocument(input);
    } catch (error) {
      threw = error instanceof AppcastError;
    }
    check(threw, `${label} must be rejected as an AppcastError`);
  }

  console.log(`PASS  appcast source: ${rejected.length + 9} checks`);
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  if (args.selfTest) {
    selfTest();
    return;
  }
  if (!args.out) fail(`--out is required\n${USAGE}`);
  const missing = ['version', 'build', 'size', 'sha256', 'download-url', 'icon-url']
    .filter((key) => args[key] === undefined);
  if (missing.length) fail(`missing ${missing.map((key) => `--${key}`).join(', ')}\n${USAGE}`);

  const doc = buildSourceDocument({
    version: args.version,
    build: args.build,
    size: Number(args.size),
    sha256: args.sha256,
    downloadURL: args['download-url'],
    date: args.date ?? new Date().toISOString(),
    iconURL: args['icon-url'],
    bundleId: args['bundle-id'] ?? DEFAULTS.bundleId,
    name: args.name ?? DEFAULTS.name,
    developer: args.developer ?? DEFAULTS.developer,
    subtitle: args.subtitle ?? DEFAULTS.subtitle,
    description: args.description ?? DEFAULTS.description,
    sourceId: args['source-id'] ?? DEFAULTS.sourceId,
    tint: args.tint ?? DEFAULTS.tint,
    minOS: args['min-os'] ?? DEFAULTS.minOS,
  });
  writeFileSync(args.out, `${JSON.stringify(doc, null, 2)}\n`);
  console.log(`appcast: ${args.out} -> ${doc.apps[0].bundleIdentifier} ${args.version} (${args.build})`);
}

try {
  main();
} catch (error) {
  if (error instanceof AppcastError) {
    console.error(`appcast: ${error.message}`);
    process.exit(1);
  }
  throw error;
}
