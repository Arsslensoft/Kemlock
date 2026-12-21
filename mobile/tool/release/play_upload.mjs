#!/usr/bin/env node
// Uploads a signed app bundle to a Google Play track, for .github/workflows/store.yml.
//
//   node tool/release/play_upload.mjs <package name> <app-release.aab> <track>
//
// The track is internal, alpha (closed testing), beta (open testing) or production.
// PLAY_SERVICE_ACCOUNT_JSON holds the key of a Google Cloud service account that has
// release permissions for the app in Play Console (Users and permissions).
// RELEASE_NAME, if set, names the release; RELEASE_STATUS is completed (the default)
// or draft.
//
// It talks to the Google Play Developer API with Node's own fetch and crypto and needs
// no package, so nothing from npm ever sees the key. Play takes only draft releases
// for an app that has never been reviewed: when it refuses a completed one for that
// reason, the release is made a draft instead and the run says so; roll it out from
// Play Console.

import { createSign } from 'node:crypto';
import { readFileSync, statSync } from 'node:fs';

const [packageName, bundlePath, track] = process.argv.slice(2);
if (!packageName || !bundlePath || !track) {
  console.error('usage: play_upload.mjs <package name> <app-release.aab> <track>');
  process.exit(2);
}
const account = JSON.parse(process.env.PLAY_SERVICE_ACCOUNT_JSON ?? 'null');
if (!account?.client_email || !account?.private_key) {
  console.error('PLAY_SERVICE_ACCOUNT_JSON does not hold a service account key');
  process.exit(2);
}
const status = process.env.RELEASE_STATUS || 'completed';
const releaseName = process.env.RELEASE_NAME || undefined;

const api = `https://androidpublisher.googleapis.com/androidpublisher/v3/applications/${packageName}`;
const upload = `https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications/${packageName}`;

const b64url = (data) => Buffer.from(data).toString('base64url');

async function accessToken() {
  const now = Math.floor(Date.now() / 1000);
  const claims = {
    iss: account.client_email,
    scope: 'https://www.googleapis.com/auth/androidpublisher',
    aud: account.token_uri ?? 'https://oauth2.googleapis.com/token',
    iat: now,
    exp: now + 3600,
  };
  const unsigned = `${b64url(JSON.stringify({ alg: 'RS256', typ: 'JWT' }))}.${b64url(JSON.stringify(claims))}`;
  const signature = createSign('RSA-SHA256').update(unsigned).sign(account.private_key, 'base64url');
  const response = await fetch(claims.aud, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion: `${unsigned}.${signature}`,
    }),
  });
  const body = await response.json();
  if (!response.ok) throw new Error(`token: ${response.status} ${JSON.stringify(body)}`);
  return body.access_token;
}

const token = await accessToken();

async function call(method, url, body, contentType = 'application/json') {
  const response = await fetch(url, {
    method,
    headers: { authorization: `Bearer ${token}`, 'content-type': contentType },
    body: body === undefined ? undefined : contentType === 'application/json' ? JSON.stringify(body) : body,
  });
  const text = await response.text();
  if (!response.ok) {
    const error = new Error(`${method} ${url.replace(/^https:\/\/[^/]+/, '')}: ${response.status} ${text}`);
    error.text = text;
    throw error;
  }
  return text ? JSON.parse(text) : {};
}

const edit = await call('POST', `${api}/edits`, {});
console.log(`edit ${edit.id}`);

const size = statSync(bundlePath).size;
console.log(`uploading ${bundlePath} (${(size / 1048576).toFixed(1)} MiB)`);
const bundle = await call(
  'POST',
  `${upload}/edits/${edit.id}/bundles?uploadType=media`,
  readFileSync(bundlePath),
  'application/octet-stream',
);
console.log(`version code ${bundle.versionCode}, sha256 ${bundle.sha256}`);

async function setTrack(releaseStatus) {
  return call('PUT', `${api}/edits/${edit.id}/tracks/${track}`, {
    track,
    releases: [{ name: releaseName, versionCodes: [String(bundle.versionCode)], status: releaseStatus }],
  });
}

let used = status;
try {
  await setTrack(status);
} catch (error) {
  if (status === 'draft' || !/draft app/i.test(error.text ?? '')) throw error;
  used = 'draft';
  console.log(`::warning::Play takes only draft releases until the app has been reviewed: ${track} gets a draft, to roll out from Play Console`);
  await setTrack('draft');
}

await call('POST', `${api}/edits/${edit.id}:commit`);
console.log(`committed: version code ${bundle.versionCode} on ${track} (${used})`);
