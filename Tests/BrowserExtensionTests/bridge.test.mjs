import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { normalizeHostname, startBridge, websiteHostname } from "../../BrowserExtension/bridge.mjs";

function event() {
  const listeners = [];
  return {
    addListener(listener) { listeners.push(listener); },
    emit(...arguments_) { listeners.forEach(listener => listener(...arguments_)); },
  };
}

const settle = () => new Promise(resolve => setImmediate(resolve));

function fixture({ firefox = false, consent = false } = {}) {
  const pendingTimers = new Map();
  let timerID = 0;
  let elapsed = 0;
  let wallOffset = 100_000;
  const now = () => wallOffset + elapsed;
  const clock = {
    performance: { now: () => elapsed },
    setTimeout(task, delay) {
      pendingTimers.set(++timerID, { due: elapsed + delay, task });
      return timerID;
    },
    clearTimeout(id) { pendingTimers.delete(id); },
  };
  const ports = [];
  const requests = [];
  const alarms = new Map();
  const model = {
    consent,
    window: { id: 17, focused: true, incognito: false, type: "normal", state: "normal" },
    tab: { url: "https://name:password@Example.com/private/path?query=secret#fragment", incognito: false },
    queried: [],
    rule: { id: 1 },
  };
  const api = {
    runtime: {
      connectNative(name) {
        assert.equal(name, "org.wink.browser");
        const connection = {
          onMessage: event(),
          onDisconnect: event(),
          sent: [],
          postMessage(message) { this.sent.push(message); },
          disconnect() {},
        };
        ports.push(connection);
        return connection;
      },
      onStartup: event(),
      onInstalled: event(),
    },
    alarms: {
      async create(name, params) { alarms.set(name, params.when); },
      async clear(name) { alarms.delete(name); },
      onAlarm: event(),
    },
    windows: {
      WINDOW_ID_NONE: -1,
      async getLastFocused() { return model.window; },
      onFocusChanged: event(),
      onRemoved: event(),
    },
    tabs: {
      async query(info) {
        model.queried.push(info);
        return [model.tab];
      },
      onActivated: event(),
      onAttached: event(),
      onUpdated: event(),
      onRemoved: event(),
      onReplaced: event(),
    },
    declarativeNetRequest: {
      async updateSessionRules(update) {
        if (update.addRules && model.rejectNextRule) {
          model.rejectNextRule = false;
          throw new Error("Replacement rejected");
        }
        if (update.removeRuleIds.length) model.rule = null;
        if (update.addRules) model.rule = update.addRules[0];
      },
    },
    permissions: {
      async contains() { return model.consent; },
      async request(permission) {
        requests.push(permission);
        model.consent = true;
        return true;
      },
      onAdded: event(),
      onRemoved: event(),
    },
    action: {
      async setTitle({ title }) { model.title = title; },
      onClicked: event(),
    },
  };
  if (firefox) {
    api.runtime.getBrowserInfo = async () => ({ name: "Firefox" });
    delete api.tabs.onReplaced;
  }
  startBridge(api, clock, now);
  return {
    api,
    model,
    ports,
    alarms,
    requests,
    now,
    send(state = {}) {
      ports.at(-1).onMessage.emit({
        type: "state", tracking: false, blocking: false, domains: [], expiresAt: now() + 6_000, ...state,
      });
    },
    shiftClock(amount) { wallOffset += amount; },
    advance(amount) {
      elapsed += amount;
      for (const [id, { due, task }] of pendingTimers) {
        if (due > elapsed) continue;
        pendingTimers.delete(id);
        task();
      }
    },
  };
}

test("manifest pins both native-messaging IDs and asks for tab access only when requested", async () => {
  const manifest = JSON.parse(await readFile(new URL("../../BrowserExtension/manifest.json", import.meta.url)));
  const hash = createHash("sha256").update(Buffer.from(manifest.key, "base64")).digest("hex");
  const chromeID = hash.slice(0, 32).replace(/./g, digit => String.fromCharCode(97 + Number.parseInt(digit, 16)));
  assert.equal(chromeID, "ondlkkgoojehpidcppniiegplknkaioa");
  assert.equal(manifest.browser_specific_settings.gecko.id, "browser@wink.org");
  assert.equal(manifest.incognito, "not_allowed");
  assert.equal(manifest.permissions.includes("tabs"), false);
  assert.deepEqual(manifest.optional_permissions, ["tabs"]);
  assert.equal(manifest.content_scripts, undefined);
  assert.equal(manifest.host_permissions, undefined);
});

test("only canonical web hostnames survive normalization", () => {
  assert.equal(websiteHostname("https://user:pass@ExAmPlE.org./some/path?query=value#tag"), "example.org");
  assert.equal(websiteHostname("https://münich.example"), "xn--mnich-kva.example");
  assert.equal(normalizeHostname(" docs.Example.org. "), "docs.example.org");
  for (const bad of ["localhost", "intranet", "-no.example", "example..org", "*.example.org", "https://example.org", "example.org/path"]) {
    assert.equal(normalizeHostname(bad), null);
  }
  for (const url of [undefined, "http://localhost:8794/", "chrome://settings", "file:///Users/name/document", "about:blank", "not a URL"]) {
    assert.equal(websiteHostname(url), null);
  }
});

test("tracking needs app opt-in and browser permission; focus and private mode clear the last domain", async () => {
  const { api, model, ports, requests, send } = fixture();
  const [{ sent }] = ports;
  await settle();
  assert.deepEqual(sent, [{ type: "hello" }]);
  api.tabs.onActivated.emit();
  api.action.onClicked.emit();
  await settle();
  assert.equal(requests.length, 0);
  assert.equal(model.queried.length, 0);

  send({ tracking: true });
  await settle();
  assert.match(model.title, /Click to allow/);
  assert.equal(model.queried.length, 0);
  api.action.onClicked.emit();
  await settle();
  assert.deepEqual(requests, [{ permissions: ["tabs"] }]);
  assert.deepEqual(model.queried, [{ active: true, windowId: 17 }]);
  assert.deepEqual(sent.at(-1), { type: "activeDomain", domain: "example.com" });

  api.windows.onFocusChanged.emit(-1);
  api.tabs.onUpdated.emit(19, { url: model.tab.url }, { active: true });
  await settle();
  assert.deepEqual(sent.at(-1), { type: "activeDomain", domain: null });
  assert.equal(model.queried.length, 1);
  model.window = { ...model.window, incognito: true, id: 31 };
  api.windows.onFocusChanged.emit(31);
  await settle();
  assert.equal(model.queried.length, 1);
  assert.equal(sent.at(-1).domain, null);
});

test("Firefox asks for optional browsing-activity consent and clears the domain when revoked", async () => {
  const { api, model, ports, requests, send } = fixture({ firefox: true });
  send({ tracking: true });
  api.action.onClicked.emit();
  await settle();
  assert.deepEqual(requests, [{ permissions: ["tabs"], data_collection: ["browsingActivity"] }]);
  assert.equal(ports[0].sent.at(-1).domain, "example.com");
  model.consent = false;
  api.permissions.onRemoved.emit();
  await settle();
  assert.deepEqual(ports[0].sent.at(-1), { type: "activeDomain", domain: null });
});

test("an in-flight tab lookup cannot access its URL once app tracking is disabled", async () => {
  const { api, ports, send } = fixture({ consent: true });
  await settle();
  let finishLookup;
  let readURL = false;
  api.tabs.query = () => new Promise(resolve => { finishLookup = resolve; });
  send({ tracking: true });
  await settle();
  send({ tracking: false });
  finishLookup([{ incognito: false, get url() { readURL = true; return "https://old.example"; } }]);
  await settle();
  assert.equal(readURL, false);
  assert.deepEqual(ports[0].sent, [{ type: "hello" }, { type: "activeDomain", domain: null }]);
});

test("enabling tracking again samples the current hostname without waiting for another tab event", async () => {
  const { model, ports, send } = fixture({ consent: true });
  await settle();
  send({ tracking: true });
  await settle();
  send({ tracking: false });
  model.tab.url = "https://next.example/a/private/path";
  send({ tracking: true });
  await settle();
  assert.deepEqual(ports[0].sent, [
    { type: "hello" },
    { type: "activeDomain", domain: "example.com" },
    { type: "activeDomain", domain: null },
    { type: "activeDomain", domain: "next.example" },
  ]);
});

test("blocking uses session rules for top-level navigation and clears on an empty, ended, or stale lease", async () => {
  const { model, send, advance, shiftClock } = fixture();
  await settle();
  assert.equal(model.rule, null);
  send({ blocking: true, domains: [" EXAMPLE.org. ", "example.org", "not valid", "www.other.example"] });
  await settle();
  assert.deepEqual(model.rule, {
    id: 1, priority: 1, action: { type: "block" },
    condition: { requestDomains: ["example.org", "www.other.example"], resourceTypes: ["main_frame"] },
  });
  assert.equal(model.queried.length, 0);
  send({ blocking: true, domains: [] });
  await settle();
  assert.equal(model.rule, null);
  send({ blocking: true, domains: ["example.org"], expiresAt: 999_999 });
  await settle();
  shiftClock(-50_000);
  advance(15_000);
  await settle();
  assert.equal(model.rule, null);
  send({ blocking: true, domains: ["example.org"] });
  await settle();
  send({ blocking: false });
  await settle();
  assert.equal(model.rule, null);
});

test("rejected rules fail open, and a disconnected host cannot leave a late rule in place", async () => {
  const { api, model, ports, send, advance } = fixture();
  send({ blocking: true, domains: ["first.example"] });
  await settle();
  model.rejectNextRule = true;
  send({ blocking: true, domains: ["second.example"] });
  await settle();
  assert.equal(model.rule, null);

  const update = api.declarativeNetRequest.updateSessionRules;
  let finishInstall;
  api.declarativeNetRequest.updateSessionRules = change => change.addRules
    ? new Promise(resolve => { finishInstall = () => resolve(update(change)); })
    : update(change);
  send({ blocking: true, domains: ["late.example"] });
  await settle();
  ports[0].onDisconnect.emit();
  finishInstall();
  await settle();
  assert.equal(model.rule, null);
  advance(1_000);
  assert.deepEqual(ports[1].sent, [{ type: "hello" }]);
  ports[0].onMessage.emit({ type: "state", blocking: true, domains: ["old.example"], expiresAt: 1_000_000 });
  await settle();
  assert.equal(model.rule, null);
});

test("a strict lease blocks top-level HTTP and HTTPS without domain blocking or tracking", async () => {
  for (const firefox of [false, true]) {
    const { api, model, ports, send } = fixture({ firefox });
    send({ blockAll: true });
    await settle();
    assert.deepEqual(model.rule, {
      id: 1, priority: 1, action: { type: "block" },
      condition: { regexFilter: "^https?://", resourceTypes: ["main_frame"] },
    });
    const matches = new RegExp(model.rule.condition.regexFilter, "i");
    for (const url of ["https://example.org/path", "http://localhost:8794/"]) assert.match(url, matches);
    for (const url of ["file:///tmp/test", "about:blank", "chrome://settings", "blob:https://example.org/id"]) {
      assert.doesNotMatch(url, matches);
    }
    api.tabs.onActivated.emit();
    api.tabs.onUpdated.emit(1, { url: "https://example.org/" }, { active: true });
    await settle();
    assert.deepEqual(model.queried, []);
    assert.deepEqual(ports[0].sent, [{ type: "hello" }]);
    assert.match(model.title, /New web navigation is blocked/);

    send({ blockAll: true, blocking: true, domains: ["example.org"] });
    await settle();
    assert.equal(model.rule.condition.regexFilter, "^https?://");
    send({ blocking: true, domains: ["example.org"] });
    await settle();
    assert.deepEqual(model.rule.condition, { requestDomains: ["example.org"], resourceTypes: ["main_frame"] });
    send({ blockAll: "true" });
    await settle();
    assert.equal(model.rule, null);
  }
});

test("a replayed strict heartbeat cannot extend its lease after a wall clock change", async () => {
  const { model, alarms, now, send, shiftClock, advance } = fixture();
  send({ blockAll: true, expiresAt: 101_000 });
  await settle();
  assert.ok(model.rule);
  advance(200);
  shiftClock(-300);
  send({ blockAll: true, expiresAt: 101_000 });
  await settle();
  assert.equal(alarms.get("wink-lease"), now() + 800);
  advance(800);
  await settle();
  assert.equal(model.rule, null);
  send({ blockAll: true, expiresAt: 101_000 });
  await settle();
  assert.equal(model.rule, null);
});

test("connected: false clears state, blocking rules, active domain, and updates toolbar title", async () => {
  const { model, ports, alarms, send } = fixture({ consent: true });
  send({ connected: true, tracking: true, blocking: true, domains: ["example.org"] });
  await settle();
  assert.ok(model.rule);
  assert.ok(alarms.has("wink-lease"));
  assert.deepEqual(ports[0].sent.at(-1), { type: "activeDomain", domain: "example.com" });

  send({ connected: false, tracking: false, blocking: false, blockAll: false, domains: [], expiresAt: 0 });
  await settle();
  assert.equal(model.rule, null);
  assert.equal(alarms.has("wink-lease"), false);
  assert.deepEqual(ports[0].sent.at(-1), { type: "activeDomain", domain: null });
  assert.equal(model.title, "Wink — Open Wink to connect");
});

test("reconnect alarm clears on connect, permissions.onRemoved invalidates in-flight lookups, and tabs.onAttached updates domain", async () => {
  const { api, model, ports, alarms, send, advance } = fixture({ consent: true });
  await settle();
  ports[0].onDisconnect.emit();
  assert.ok(alarms.has("wink-reconnect"));
  advance(1_000);
  assert.equal(alarms.has("wink-reconnect"), false);

  let finishLookup;
  api.tabs.query = () => new Promise(resolve => { finishLookup = resolve; });
  send({ tracking: true });
  await settle();
  model.consent = false;
  api.permissions.onRemoved.emit();
  finishLookup([{ incognito: false, url: "https://stale.example/" }]);
  await settle();
  assert.equal(ports[1].sent.some(m => m.domain === "stale.example"), false);

  model.consent = true;
  api.tabs.query = async () => [{ incognito: false, url: "https://attached.example/page" }];
  api.permissions.onAdded.emit();
  await settle();
  assert.equal(ports[1].sent.at(-1).domain, "attached.example");

  api.windows.onFocusChanged.emit(99);
  model.window = { id: 17, focused: true, incognito: false, type: "normal", state: "normal" };
  api.tabs.query = async () => [{ incognito: false, url: "https://reattached.example/path" }];
  api.tabs.onAttached.emit();
  await settle();
  assert.equal(ports[1].sent.at(-1).domain, "reattached.example");
});

test("windows.get returning unfocused falls back to getLastFocused, tabs.onRemoved clears domain, and strict lease expires after abrupt host death", async () => {
  const { api, model, ports, send, advance } = fixture({ consent: true });
  api.windows.get = async id => ({ id, focused: false, type: "normal", incognito: false, state: "normal" });
  api.windows.onFocusChanged.emit(42);
  send({ tracking: true, blockAll: true });
  await settle();
  assert.equal(ports[0].sent.at(-1).domain, "example.com");
  assert.equal(model.rule.condition.regexFilter, "^https?://");

  api.tabs.onUpdated.emit(1, { url: "https://ignored.example" }, undefined);
  await settle();
  assert.equal(ports[0].sent.at(-1).domain, "example.com");

  api.tabs.query = async () => [];
  api.tabs.onRemoved.emit();
  await settle();
  assert.equal(ports[0].sent.at(-1).domain, null);

  advance(6_000);
  await settle();
  assert.equal(model.rule, null);
});

test("cleanup retries after a disconnect or lease expiry if both attempts fail", async () => {
  const { api, model, alarms, now, send, advance } = fixture();
  send({ connected: true, blockAll: true });
  await settle();
  assert.ok(model.rule);

  const originalUpdate = api.declarativeNetRequest.updateSessionRules;
  let remainingFailures = 2;
  api.declarativeNetRequest.updateSessionRules = async update => {
    if (remainingFailures > 0) {
      remainingFailures -= 1;
      throw new Error("Transient DNR error");
    }
    return originalUpdate(update);
  };

  send({ connected: false, tracking: false, blocking: false, blockAll: false, domains: [], expiresAt: 0 });
  await settle();
  assert.equal(remainingFailures, 0);
  assert.ok(model.rule);
  assert.equal(alarms.get("wink-lease"), now() + 1_000);

  advance(1_000);
  await settle();
  assert.equal(model.rule, null);
  assert.equal(alarms.has("wink-lease"), false);

  send({ connected: true, blockAll: true, expiresAt: now() + 2_000 });
  await settle();
  assert.ok(model.rule);

  remainingFailures = 2;
  advance(2_000);
  await settle();
  assert.equal(remainingFailures, 0);
  assert.ok(model.rule);
  assert.equal(alarms.get("wink-lease"), now() + 1_000);

  api.alarms.onAlarm.emit({ name: "wink-lease" });
  await settle();
  assert.equal(model.rule, null);
  assert.equal(alarms.has("wink-lease"), false);
});

test("Firefox ignores a closing tab or window when refreshing the active domain", async () => {
  const { api, model, ports, send } = fixture({ firefox: true, consent: true });
  await settle();
  model.tab = { id: 19, url: "https://closing.example/page", incognito: false };
  send({ tracking: true });
  await settle();
  assert.equal(ports[0].sent.at(-1).domain, "closing.example");

  api.tabs.onRemoved.emit(19, { windowId: 17, isWindowClosing: false });
  await settle();
  assert.deepEqual(ports[0].sent.at(-1), { type: "activeDomain", domain: null });

  model.tab = { id: 20, url: "https://window.example/page", incognito: false };
  api.tabs.onActivated.emit({ tabId: 20, windowId: 17 });
  await settle();
  assert.equal(ports[0].sent.at(-1).domain, "window.example");

  api.tabs.onRemoved.emit(20, { windowId: 17, isWindowClosing: true });
  await settle();
  assert.deepEqual(ports[0].sent.at(-1), { type: "activeDomain", domain: null });

  api.windows.get = async id => ({ id, focused: true, type: "normal", incognito: false, state: "normal" });
  model.tab = { id: 21, url: "https://last-window.example/doc", incognito: false };
  api.windows.onFocusChanged.emit(17);
  await settle();
  assert.equal(ports[0].sent.at(-1).domain, "last-window.example");

  api.windows.getLastFocused = async () => { throw new Error("No windows"); };
  api.windows.onRemoved.emit(17);
  await settle();
  assert.deepEqual(ports[0].sent.at(-1), { type: "activeDomain", domain: null });
});

test("late completion of an old removal preserves the next lease alarm", async () => {
  const { api, model, send, alarms, now } = fixture();
  send({ blockAll: true });
  await settle();

  let resume;
  const waiting = new Promise(resolve => { resume = resolve; });
  const original = api.declarativeNetRequest.updateSessionRules;
  api.declarativeNetRequest.updateSessionRules = async update => {
    await waiting;
    await original(update);
  };
  send({ connected: false });
  await settle();
  const expiresAt = now() + 14_000;
  send({ blocking: true, domains: ["later.example"], expiresAt });
  await settle();
  assert.equal(alarms.get("wink-lease"), expiresAt);

  resume();
  await settle();
  assert.deepEqual(model.rule?.condition.requestDomains, ["later.example"]);
  assert.equal(alarms.get("wink-lease"), expiresAt);
});
