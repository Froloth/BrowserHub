// BrowserHub Chrome extension: the "extension" engine. It answers the native messaging host dev.browserhub.host and
// drives the selected tab through chrome.debugger. Based on mac-pilot 6965390 chrome-extension/background.js
// (see THIRD_PARTY_NOTICES.md), changed for the core rule of docs/MIGRATION_PLAN.md: page scripts run only in an
// isolated world that BrowserHub makes, input is only Input.* (trusted events), and Runtime.enable is never sent.
const HOST = 'dev.browserhub.host', IDLE_MS = 5 * 60 * 1000, NAV = {back: 'goBack', forward: 'goForward', reload: 'reload'};
// Chrome takes at most 64 MiB from the extension in one native message. Larger replies are refused here.
const MAX_REPLY = 64 * 1024 * 1024 - 1024;
// The only protocol commands BrowserHub sends to the user's tab. Runtime.enable is not among them, and
// Runtime.evaluate must name an execution context (BrowserHub's isolated world), so nothing runs in the main world.
const CDP_METHODS = new Set(['Page.getFrameTree', 'Page.createIsolatedWorld', 'Runtime.evaluate', 'Page.captureScreenshot',
  'Network.getResponseBody', 'Network.getCookies', 'Input.dispatchMouseEvent', 'Input.dispatchKeyEvent', 'Input.insertText']);
let port = null, current = null, lastUsed = 0;
const attached = new Set(), logs = new Map();

class Refusal extends Error { constructor(message, kind) { super(message); this.kind = kind; } }

// A random id of this Chrome profile. The host names its socket after it, so profiles never share or remove a socket.
let profileID;
function profile() {
  return profileID ??= chrome.storage.local.get('profile').then(async ({profile}) => {
    if (/^[0-9a-f]{16}$/.test(profile ?? '')) return profile;
    const id = crypto.randomUUID().replaceAll('-', '').slice(0, 16);
    await chrome.storage.local.set({profile: id});
    return id;
  }).catch(error => { profileID = null; throw error; });
}

// Tabs where the user pressed Cancel on the debugging bar. Kept for the browser session, across worker restarts.
let canceledTabs;
function canceled() {
  return canceledTabs ??= chrome.storage.session.get('canceled').then(({canceled}) => new Set(canceled ?? []));
}

function connect() {
  if (port) return;
  const host = port = chrome.runtime.connectNative(HOST);
  host.onMessage.addListener(async ({id, method, params}) => {
    lastUsed = Date.now();
    let reply;
    try { reply = {id, result: (await run(method, params || {})) ?? null}; }
    catch (e) { reply = {id, error: String(e?.message ?? e), kind: e?.kind ?? 'browser'}; }
    if (JSON.stringify(reply).length > MAX_REPLY) reply = {id, error: method + ': the answer is larger than 64 MiB.', kind: 'browser'};
    if (port === host) host.postMessage(reply);
  });
  host.onDisconnect.addListener(() => { void chrome.runtime.lastError; if (port === host) port = null; });
  profile().then(id => { if (port === host) host.postMessage({hello: {profile: id, version: chrome.runtime.getManifest().version}}); });
}
chrome.alarms.create('browserhub', {periodInMinutes: 1});
chrome.alarms.onAlarm.addListener(() => {
  connect();
  if (attached.size && Date.now() - lastUsed > IDLE_MS) {
    for (const tabId of attached) chrome.debugger.detach({tabId}).catch(() => {});
    attached.clear();
  }
});
connect();

async function currentTab() {
  if (current != null) {
    try { return await chrome.tabs.get(current); }
    catch { throw new Refusal('The selected tab disappeared. Use tabs, open, or select_tab.', 'missingTab'); }
  }
  const [tab] = await chrome.tabs.query({active: true, lastFocusedWindow: true});
  if (!tab) throw new Refusal('Chrome has no open tab. Use the open action.', 'missingTab');
  return (current = tab.id), tab;
}
// Every action on a tab checks this before it changes anything there: navigation, history, selecting, closing and the
// debugger. Other tabs are not affected.
async function refuseCanceled(tabId) {
  if ((await canceled()).has(tabId)) {
    throw new Refusal('The user stopped BrowserHub in this tab (Cancel on the debugging bar). Do not try again in this tab; tell the user.', 'refused');
  }
  return tabId;
}
async function debuggedTab() {
  const tabId = await refuseCanceled((await currentTab()).id);
  if (!attached.has(tabId)) {
    try { await chrome.debugger.attach({tabId}, '1.3'); }
    catch (e) {
      // After a worker restart the debugger can still be attached to this extension.
      const mine = (await chrome.debugger.getTargets()).some(t => t.tabId === tabId && t.attached && t.extensionId === chrome.runtime.id);
      if (!mine) throw e;
    }
    attached.add(tabId); logs.set(tabId, {requests: new Map()});
    // Network only: Runtime.enable would let the page notice the debugger.
    await chrome.debugger.sendCommand({tabId}, 'Network.enable');
  }
  return tabId;
}
chrome.debugger.onDetach.addListener(async ({tabId}, reason) => {
  attached.delete(tabId);
  if (reason !== 'canceled_by_user') return;
  const set = await canceled();
  set.add(tabId);
  await chrome.storage.session.set({canceled: [...set]});
});
chrome.tabs.onRemoved.addListener(async tabId => {
  logs.delete(tabId);
  const set = await canceled();
  if (set.delete(tabId)) await chrome.storage.session.set({canceled: [...set]});
});
chrome.debugger.onEvent.addListener(({tabId}, method, p) => {
  const log = logs.get(tabId); if (!log) return;
  const req = log.requests.get(p.requestId);
  if (method === 'Network.requestWillBeSent') {
    log.requests.set(p.requestId, {id: p.requestId, method: p.request.method, url: p.request.url, type: p.type || ''});
    if (log.requests.size > 500) log.requests.delete(log.requests.keys().next().value);
  } else if (method === 'Network.responseReceived' && req) Object.assign(req, {status: p.response.status, mime: p.response.mimeType});
  else if (method === 'Network.loadingFailed' && req) req.failed = p.errorText;
});

function checkCommand(method, params) {
  if (!CDP_METHODS.has(method)) throw new Refusal('BrowserHub does not run the protocol command ' + method + ' in the user\'s Chrome.', 'refused');
  if (method === 'Runtime.evaluate' && (!Number.isInteger(params.contextId) || params.userGesture || params.includeCommandLineAPI)) {
    throw new Refusal('BrowserHub runs page scripts only in its isolated world, without a user gesture.', 'refused');
  }
}

async function run(method, p) {
  if (NAV[method]) return void await chrome.tabs[NAV[method]](await refuseCanceled((await currentTab()).id));
  switch (method) {
    case 'tabs': {
      const shown = (await currentTab().catch(() => null))?.id;
      return (await chrome.tabs.query({})).map(t => ({id: t.id, window: t.windowId, active: t.active, current: t.id === shown, title: t.title, url: t.url}));
    }
    case 'open': {
      const tab = await chrome.tabs.create({url: p.url}).catch(async () => (await chrome.windows.create({url: p.url, focused: false})).tabs[0]);
      return (current = tab.id);
    }
    case 'navigate': return void await chrome.tabs.update(await refuseCanceled((await currentTab()).id), {url: p.url});
    case 'select': current = (await chrome.tabs.update(await refuseCanceled(Number(p.tab)), {active: true})).id; return null;
    case 'close': return void await chrome.tabs.remove(await refuseCanceled(Number(p.tab)));
    case 'cdp': {
      const params = p.params || {};
      checkCommand(p.method, params);
      return chrome.debugger.sendCommand({tabId: await debuggedTab()}, p.method, params);
    }
    case 'log': return {requests: [...logs.get(await debuggedTab()).requests.values()]};
    default: throw new Error('Unknown command ' + method);
  }
}
