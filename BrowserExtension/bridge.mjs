const nativeHost = "org.wink.browser";
const ruleID = 1;
const leaseAlarm = "wink-lease";
const reconnectAlarm = "wink-reconnect";
const maxLeaseMilliseconds = 15_000;

export function normalizeHostname(value) {
  if (typeof value !== "string") return null;
  const host = value.trim().toLowerCase().replace(/\.$/, "");
  if (!host || host.length > 253) return null;
  const labels = host.split(".");
  if (labels.length < 2) return null;
  const dnsLabel = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/;
  return labels.every(label => dnsLabel.test(label)) ? host : null;
}

export function websiteHostname(url) {
  if (typeof url !== "string") return null;
  try {
    const parsed = new URL(url);
    return parsed.protocol === "https:" || parsed.protocol === "http:"
      ? normalizeHostname(parsed.hostname)
      : null;
  } catch {
    return null;
  }
}

export function startBridge(api, clock = globalThis, now = Date.now) {
  let port = null;
  let state = null;
  let advertisedLease = null;
  let lastReported;
  let domainRevision = 0;
  let consentRevision = 0;
  let hasConsent = false;
  let focusedWindowID;
  let leaseTimer;
  let cleanupDelay = 1_000;
  let reconnectTimer;
  let reconnectDelay = 1_000;
  let currentTitle;
  let appliedRule;
  let ruleUpdates = Promise.resolve();
  const trackingPermission = { permissions: ["tabs"] };
  if (typeof api.runtime.getBrowserInfo === "function") {
    trackingPermission.data_collection = ["browsingActivity"];
  }

  function liveState() {
    return state && state.expiresAt > now() && state.monotonicDeadline > clock.performance.now() ? state : null;
  }

  function syncBlockingRule() {
    ruleUpdates = ruleUpdates.then(async () => {
      const current = liveState();
      const blockAll = current?.blockAll === true;
      const domains = current?.blocking ? current.domains : [];
      const rule = blockAll ? "*" : domains.join(",");
      if (rule === appliedRule) return;

      const update = { removeRuleIds: [ruleID] };
      if (blockAll || domains.length) {
        update.addRules = [{
          id: ruleID,
          priority: 1,
          action: { type: "block" },
          condition: blockAll
            ? { regexFilter: "^https?://", resourceTypes: ["main_frame"] }
            : { requestDomains: domains, resourceTypes: ["main_frame"] },
        }];
      }
      try {
        await api.declarativeNetRequest.updateSessionRules(update);
        appliedRule = rule;
      } catch {
        // A rejected atomic replacement can leave the previous rule in place.
        appliedRule = undefined;
        try {
          await api.declarativeNetRequest.updateSessionRules({ removeRuleIds: [ruleID] });
          appliedRule = "";
        } catch {
          // A disconnect or expired lease may be the last message. Retry cleanup
          // only while offline, without disturbing a newer lease received during the await.
          if (!liveState()) {
            clock.clearTimeout(leaseTimer);
            leaseTimer = clock.setTimeout(checkExpiry, cleanupDelay);
            void Promise.resolve(api.alarms.create(leaseAlarm, { when: now() + cleanupDelay })).catch(() => {});
            cleanupDelay = Math.min(cleanupDelay * 2, 30_000);
          }
          return;
        }
      }
      cleanupDelay = 1_000;
    });
  }

  function publishDomain(domain) {
    if (!port || domain === lastReported) return;
    try {
      port.postMessage({ type: "activeDomain", domain });
      lastReported = domain;
    } catch {
      disconnect(port);
    }
  }

  async function reportActiveTab({ ignoredTabId, ignoredWindowId } = {}) {
    const revision = ++domainRevision;
    if (!liveState()?.tracking || !hasConsent) return;
    if (focusedWindowID === api.windows.WINDOW_ID_NONE) {
      publishDomain(null);
      return;
    }
    let domain = null;
    try {
      let window = focusedWindowID !== undefined && focusedWindowID !== ignoredWindowId
        && typeof api.windows.get === "function"
        ? await api.windows.get(focusedWindowID).catch(() => null)
        : null;
      if (!window?.focused || window.id === ignoredWindowId) {
        window = await api.windows.getLastFocused();
      }
      if (revision !== domainRevision || !liveState()?.tracking || !hasConsent) return;
      if (window?.focused && window.id !== ignoredWindowId && window.type === "normal" && !window.incognito
        && window.state !== "minimized" && Number.isInteger(window.id)) {
        const tabs = await api.tabs.query({ active: true, windowId: window.id });
        if (revision !== domainRevision || !liveState()?.tracking || !hasConsent) return;
        const tab = tabs?.find(candidate => candidate && (ignoredTabId === undefined || candidate.id !== ignoredTabId));
        if (tab && !tab.incognito) domain = websiteHostname(tab.url);
      }
    } catch {
      // If the tab or window closed during lookup, clear its former domain.
    }
    if (revision === domainRevision && liveState()?.tracking && hasConsent) publishDomain(domain);
  }

  function updateTitle() {
    const current = liveState();
    let detail;
    if (!current) {
      detail = "Open Wink to connect";
    } else if (current.blockAll) {
      detail = "New web navigation is blocked during this break";
    } else if (current.tracking && !hasConsent) {
      detail = "Click to allow website domain tracking";
    } else {
      detail = current.tracking ? "Website domain tracking is on" : "Website domain tracking is off";
    }
    const title = `Wink — ${detail}`;
    if (title === currentTitle) return;
    currentTitle = title;
    void api.action.setTitle({ title }).catch(() => {});
  }

  async function refreshConsent() {
    const revision = ++consentRevision;
    const allowed = await api.permissions.contains(trackingPermission).catch(() => false);
    if (revision !== consentRevision) return;
    hasConsent = allowed;
    if (!hasConsent && liveState()?.tracking) publishDomain(null);
    updateTitle();
    void reportActiveTab();
  }

  function clearState() {
    ++domainRevision;
    if (lastReported) publishDomain(null);
    state = null;
    clock.clearTimeout(leaseTimer);
    void Promise.resolve(api.alarms.clear?.(leaseAlarm)).catch(() => {});
    syncBlockingRule();
    updateTitle();
  }

  function checkExpiry() {
    const current = liveState();
    if (!current) {
      clearState();
      return;
    }
    clock.clearTimeout(leaseTimer);
    const remaining = Math.min(current.expiresAt - now(), current.monotonicDeadline - clock.performance.now());
    leaseTimer = clock.setTimeout(checkExpiry, Math.max(1, Math.ceil(remaining)));
  }

  function receive(message) {
    if (message?.type !== "state") return;
    if (message.connected === false) {
      advertisedLease = null;
      clearState();
      return;
    }
    const receivedAt = now();
    if (!Number.isFinite(message.expiresAt) || message.expiresAt <= receivedAt) {
      clearState();
      return;
    }
    reconnectDelay = 1_000;
    const wasTracking = liveState()?.tracking;
    const tracking = message.tracking === true;
    const blocking = message.blocking === true;
    const blockAll = message.blockAll === true;
    const domains = blocking && Array.isArray(message.domains)
      ? [...new Set(message.domains.map(normalizeHostname).filter(Boolean))].sort()
      : [];
    const expiresAt = Math.min(message.expiresAt, receivedAt + maxLeaseMilliseconds);
    const monotonicNow = clock.performance.now();
    const announcedDeadline = monotonicNow + expiresAt - receivedAt;
    const monotonicDeadline = advertisedLease?.expiresAt === message.expiresAt
      ? Math.min(advertisedLease.monotonicDeadline, announcedDeadline)
      : announcedDeadline;
    advertisedLease = { expiresAt: message.expiresAt, monotonicDeadline };
    const lifetime = monotonicDeadline - monotonicNow;
    if (lifetime <= 0) {
      clearState();
      return;
    }
    state = { tracking, blocking, blockAll, domains, expiresAt, monotonicDeadline };
    clock.clearTimeout(leaseTimer);
    leaseTimer = clock.setTimeout(checkExpiry, lifetime);
    // An alarm can clean up if the browser unloads the background context.
    void Promise.resolve(api.alarms.create(leaseAlarm, { when: receivedAt + lifetime })).catch(() => {});
    syncBlockingRule();
    if (!tracking && (wasTracking || lastReported)) {
      ++domainRevision;
      publishDomain(null);
    } else if (tracking && !wasTracking) {
      lastReported = undefined;
      void reportActiveTab();
    }
    updateTitle();
  }

  function scheduleReconnect() {
    if (reconnectTimer !== undefined) return;
    const delay = reconnectDelay;
    reconnectDelay = Math.min(reconnectDelay * 2, 30_000);
    reconnectTimer = clock.setTimeout(connect, delay);
    void Promise.resolve(api.alarms.create(reconnectAlarm, { when: now() + delay })).catch(() => {});
  }

  function disconnect(connection) {
    if (port !== connection) return;
    port = null;
    advertisedLease = null;
    lastReported = undefined;
    try {
      connection.disconnect();
    } catch {
      // The browser already closed the port.
    }
    clearState();
    scheduleReconnect();
  }

  function connect() {
    clock.clearTimeout(reconnectTimer);
    reconnectTimer = undefined;
    void Promise.resolve(api.alarms.clear?.(reconnectAlarm)).catch(() => {});
    if (port) return;
    try {
      const connection = api.runtime.connectNative(nativeHost);
      port = connection;
      connection.onMessage.addListener(message => {
        if (port === connection) receive(message);
      });
      connection.onDisconnect.addListener(() => {
        void api.runtime.lastError;
        disconnect(connection);
      });
      connection.postMessage({ type: "hello" });
    } catch {
      if (port) disconnect(port);
      else scheduleReconnect();
    }
  }

  api.alarms.onAlarm.addListener(({ name }) => {
    if (name === leaseAlarm) checkExpiry();
    if (name === reconnectAlarm) connect();
  });
  api.runtime.onStartup.addListener(connect);
  api.runtime.onInstalled.addListener(connect);
  api.windows.onFocusChanged.addListener(windowID => {
    focusedWindowID = windowID;
    if (windowID === api.windows.WINDOW_ID_NONE) {
      ++domainRevision;
      if (liveState()?.tracking && hasConsent) publishDomain(null);
    } else {
      void reportActiveTab();
    }
  });
  api.windows.onRemoved?.addListener(windowID => {
    if (focusedWindowID === windowID) focusedWindowID = undefined;
    void reportActiveTab({ ignoredWindowId: windowID });
  });
  api.tabs.onActivated.addListener(() => { void reportActiveTab(); });
  api.tabs.onAttached?.addListener(() => { void reportActiveTab(); });
  api.tabs.onRemoved.addListener((tabId, removeInfo) => {
    const closingWindowId = removeInfo?.isWindowClosing ? removeInfo.windowId : undefined;
    if (closingWindowId !== undefined && focusedWindowID === closingWindowId) {
      focusedWindowID = undefined;
    }
    void reportActiveTab({ ignoredTabId: tabId, ignoredWindowId: closingWindowId });
  });
  api.tabs.onReplaced?.addListener(() => { void reportActiveTab(); });
  api.tabs.onUpdated.addListener((_id, changes, tab) => {
    if (liveState()?.tracking && hasConsent && tab?.active && "url" in changes) void reportActiveTab();
  });
  api.permissions.onAdded.addListener(refreshConsent);
  api.permissions.onRemoved.addListener(() => {
    ++domainRevision;
    hasConsent = false;
    if (liveState()?.tracking) publishDomain(null);
    void refreshConsent();
  });
  api.action.onClicked.addListener(() => {
    if (liveState()?.tracking && !hasConsent) {
      void api.permissions.request(trackingPermission).then(refreshConsent).catch(() => {});
    }
  });

  syncBlockingRule();
  updateTitle();
  void refreshConsent();
  connect();
}
