(() => {
  'use strict';

  const DEFAULT_BREW_COMMAND = 'brew install --cask phucisstupid/tap/wink';
  const LATEST_RELEASE_URL = 'https://api.github.com/repos/phucisstupid/wink/releases/latest';
  const RELEASE_VERSION_PATTERN = /^v\d+\.\d+\.\d+$/;
  const RELEASE_TIMEOUT_MS = 4000;

  const THEME_STORAGE_KEY = 'wink-theme';
  const VALID_THEMES = new Set(['light', 'dark']);

  const WARNING_DURATION_MS = 5000;
  const CALM_DURATION_MS = 3000;
  const BREAK_DURATION_SECONDS = 20;
  const BREAK_DURATION_MS = BREAK_DURATION_SECONDS * 1000;
  const DOUBLE_ESCAPE_WINDOW_MS = 2000;
  const WELLNESS_VISIBLE_MS = 1500;
  const COPY_FEEDBACK_MS = 2000;

  const WELLNESS_PRESETS = Object.freeze({
    blink: Object.freeze({
      icon: './assets/glyph-blink.svg',
      text: 'Blink a few times',
      announcement: 'Blink reminder preview: Blink a few times',
    }),
    posture: Object.freeze({
      icon: './assets/glyph-posture.svg',
      text: 'Sit up straight',
      announcement: 'Posture reminder preview: Sit up straight',
    }),
  });

  const darkSchemeQuery =
    typeof window.matchMedia === 'function'
      ? window.matchMedia('(prefers-color-scheme: dark)')
      : { matches: false, addEventListener: null };

  const reducedMotionQuery =
    typeof window.matchMedia === 'function'
      ? window.matchMedia('(prefers-reduced-motion: reduce)')
      : { matches: false, addEventListener: null };

  /**
   * Subscribe safely to a MediaQueryList change event across modern and older WebKit.
   */
  function onMediaQueryChange(mediaQuery, listener) {
    if (!mediaQuery) return;
    if (typeof mediaQuery.addEventListener === 'function') {
      mediaQuery.addEventListener('change', listener);
    } else if (typeof mediaQuery.addListener === 'function') {
      mediaQuery.addListener(listener);
    }
  }

  /**
   * Centralized polite live-region announcer with VoiceOver repeat handling.
   */
  function createAnnouncer() {
    const liveEl = document.querySelector('[data-wink-live]');
    let lastMessage = '';
    let rafId = 0;

    return function announce(rawMessage) {
      if (!liveEl || !rawMessage) return;
      let message = String(rawMessage).trim();
      if (!message) return;

      // VoiceOver suppresses consecutive identical strings; vary with a no-break space.
      if (message === lastMessage) {
        message += '\u00A0';
      }
      lastMessage = message;

      if (rafId) {
        window.cancelAnimationFrame(rafId);
      }
      liveEl.textContent = '';
      rafId = window.requestAnimationFrame(() => {
        rafId = 0;
        liveEl.textContent = message;
      });
    };
  }

  /**
   * 1. Theme Switcher (System / Dark / Light) synced with localStorage and color-scheme meta.
   */
  function initThemeSwitcher(announce) {
    const toggleButtons = Array.from(document.querySelectorAll('[data-wink-theme-toggle]'));
    const globalLabels = Array.from(document.querySelectorAll('[data-wink-theme-label]'));
    const colorSchemeMeta = document.querySelector('meta[name="color-scheme"]');

    function readStoredTheme() {
      try {
        const stored = window.localStorage.getItem(THEME_STORAGE_KEY);
        return VALID_THEMES.has(stored) ? stored : null;
      } catch {
        return null;
      }
    }

    function writeStoredTheme(preference) {
      try {
        if (preference && VALID_THEMES.has(preference)) {
          window.localStorage.setItem(THEME_STORAGE_KEY, preference);
        } else {
          window.localStorage.removeItem(THEME_STORAGE_KEY);
        }
      } catch {
        // Storage can be blocked in private/restricted contexts; theme still applies in memory.
      }
    }

    function getSystemTheme() {
      return darkSchemeQuery.matches ? 'dark' : 'light';
    }

    function getNextPreference(currentPreference) {
      const systemTheme = getSystemTheme();
      const oppositeOfSystem = systemTheme === 'dark' ? 'light' : 'dark';
      if (currentPreference === null) {
        return oppositeOfSystem;
      }
      if (currentPreference === oppositeOfSystem) {
        return systemTheme;
      }
      return null;
    }

    function formatModeName(preference) {
      if (preference === 'dark') return 'Dark';
      if (preference === 'light') return 'Light';
      return 'System';
    }

    let currentPreference = readStoredTheme();
    // Respect pre-applied dataset.theme if storage was unavailable but an inline script set it.
    if (currentPreference === null) {
      const preset = document.documentElement.dataset.theme;
      if (VALID_THEMES.has(preset)) {
        currentPreference = preset;
      }
    }

    function applyTheme(preference) {
      currentPreference = preference && VALID_THEMES.has(preference) ? preference : null;
      const mode = currentPreference ?? 'system';
      const resolved = currentPreference ?? getSystemTheme();
      const nextPreference = getNextPreference(currentPreference);

      if (currentPreference) {
        document.documentElement.dataset.theme = currentPreference;
        if (colorSchemeMeta) {
          colorSchemeMeta.setAttribute('content', currentPreference);
        }
      } else {
        delete document.documentElement.dataset.theme;
        if (colorSchemeMeta) {
          colorSchemeMeta.setAttribute('content', 'light dark');
        }
      }

      const currentLabel = formatModeName(currentPreference);
      const nextLabel = formatModeName(nextPreference);
      const ariaLabel = `${currentLabel} appearance — switch to ${nextLabel}`;

      for (const label of globalLabels) {
        label.textContent = currentLabel;
      }

      for (const button of toggleButtons) {
        button.dataset.themeMode = mode;
        button.dataset.themeResolved = resolved;
        button.setAttribute('aria-label', ariaLabel);
        const innerLabel = button.querySelector('[data-wink-theme-label]');
        if (innerLabel) {
          innerLabel.textContent = currentLabel;
        }
      }
    }

    applyTheme(currentPreference);

    for (const button of toggleButtons) {
      button.addEventListener('click', () => {
        const nextPreference = getNextPreference(currentPreference);
        writeStoredTheme(nextPreference);
        applyTheme(nextPreference);
        announce(`Appearance set to ${formatModeName(nextPreference)}`);
      });
    }

    // Re-sync labels when OS theme changes without wiping an explicit user override.
    onMediaQueryChange(darkSchemeQuery, () => {
      applyTheme(currentPreference);
    });

    // Stay in sync when the user changes theme in another tab.
    window.addEventListener('storage', (event) => {
      if (event.key === null || event.key === THEME_STORAGE_KEY) {
        applyTheme(readStoredTheme());
      }
    });
  }

  /**
   * 2. Homebrew Copy-to-Clipboard buttons with Async Clipboard API + safe fallback.
   */
  function legacyCopy(text) {
    const previousFocus = document.activeElement;
    const field = document.createElement('textarea');
    field.value = text;
    field.setAttribute('readonly', '');
    field.setAttribute('aria-hidden', 'true');
    field.style.position = 'fixed';
    field.style.insetBlockStart = '0';
    field.style.opacity = '0';
    field.style.pointerEvents = 'none';
    document.body.append(field);
    field.select();
    field.setSelectionRange(0, text.length);

    try {
      return document.execCommand('copy');
    } catch {
      return false;
    } finally {
      field.remove();
      if (previousFocus instanceof HTMLElement) {
        previousFocus.focus({ preventScroll: true });
      }
    }
  }

  async function writeTextToClipboard(text) {
    if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
      try {
        await navigator.clipboard.writeText(text);
        return true;
      } catch {
        // Fall through to legacyCopy when clipboard permission or secure context blocks it.
      }
    }
    return legacyCopy(text);
  }

  function initCopyButtons(announce) {
    const buttons = Array.from(document.querySelectorAll('[data-wink-copy-brew]'));
    if (buttons.length === 0) return;

    const stateMap = new WeakMap();

    function resolveCopyText(button) {
      const explicit = button.dataset.winkCopyText;
      if (explicit && explicit.trim()) return explicit.trim();

      const targetId = button.getAttribute('commandfor');
      if (targetId) {
        const target = document.getElementById(targetId);
        if (target) {
          const text =
            target instanceof HTMLInputElement || target instanceof HTMLTextAreaElement
              ? target.value.trim()
              : target.textContent.trim();
          if (text) return text;
        }
      }

      return DEFAULT_BREW_COMMAND;
    }

    function resolveLabelNode(button) {
      return button.querySelector('span:not([aria-hidden="true"])') || button;
    }

    for (const button of buttons) {
      button.addEventListener('click', async () => {
        const text = resolveCopyText(button);
        let state = stateMap.get(button);
        if (!state) {
          const labelNode = resolveLabelNode(button);
          state = {
            timerId: 0,
            labelNode,
            originalText: labelNode.textContent,
          };
          stateMap.set(button, state);
        }

        if (state.timerId) {
          window.clearTimeout(state.timerId);
          state.timerId = 0;
        }

        delete button.dataset.copied;
        delete button.dataset.failed;
        // Force reflow so repeat-click feedback transitions restart cleanly.
        void button.offsetWidth;

        const copied = await writeTextToClipboard(text);
        if (copied) {
          button.dataset.copied = 'true';
          state.labelNode.textContent = 'Copied';
          announce('Copied Homebrew install command');
        } else {
          button.dataset.failed = 'true';
          state.labelNode.textContent = 'Copy failed';
          announce('Could not copy Homebrew command');
        }

        state.timerId = window.setTimeout(() => {
          state.timerId = 0;
          delete button.dataset.copied;
          delete button.dataset.failed;
          state.labelNode.textContent = state.originalText;
        }, COPY_FEEDBACK_MS);
      });
    }
  }

  /**
   * 3 & 6. Reusable WAI-ARIA Tab Controller (Demo Tabs & Settings Sidebar).
   */
  function initTabGroup({ tabs, panels, getTabId, getPanelId, orientation = 'horizontal', onChange }) {
    if (tabs.length === 0 || panels.length === 0) {
      return { getActiveId: () => null, activate: () => {} };
    }

    const panelById = new Map();
    const usesUntilFound = panels.some((panel) => panel.getAttribute('hidden') === 'until-found');
    for (const panel of panels) {
      const id = getPanelId(panel);
      if (id) panelById.set(id, panel);
    }

    let activeId =
      getTabId(tabs.find((tab) => tab.getAttribute('aria-selected') === 'true') || tabs[0]) ||
      getTabId(tabs[0]);

    function setPanelHidden(panel, shouldHide) {
      if (shouldHide) {
        if (usesUntilFound) {
          panel.setAttribute('hidden', 'until-found');
        } else {
          panel.hidden = true;
        }
      } else {
        panel.hidden = false;
        panel.removeAttribute('hidden');
      }
    }

    const usesFocusgroup = Boolean(tabs[0].parentElement && tabs[0].parentElement.hasAttribute('focusgroup'));

    function activate(targetId, { focus = false, notify = true } = {}) {
      if (!targetId || !panelById.has(targetId)) return;
      const previousId = activeId;
      activeId = targetId;

      let activeTab = null;
      for (const tab of tabs) {
        const id = getTabId(tab);
        const isSelected = id === targetId;
        tab.setAttribute('aria-selected', isSelected ? 'true' : 'false');
        tab.tabIndex = isSelected ? 0 : -1;
        if (usesFocusgroup) {
          tab.toggleAttribute('focusgroupstart', isSelected);
        }
        if (isSelected) activeTab = tab;
      }

      for (const panel of panels) {
        const isMatch = getPanelId(panel) === targetId;
        setPanelHidden(panel, !isMatch);
      }

      if (activeTab) {
        if (focus) {
          activeTab.focus();
        }
        if (notify && typeof activeTab.scrollIntoView === 'function') {
          try {
            activeTab.scrollIntoView({
              block: 'nearest',
              inline: 'nearest',
              container: 'nearest',
            });
          } catch {
            // Ignore in environments without scrollIntoView options support.
          }
        }
      }

      if (notify && previousId !== targetId && typeof onChange === 'function') {
        onChange(targetId, previousId);
      }
    }

    // Sync initial DOM state cleanly without firing side effects.
    activate(activeId, { focus: false, notify: false });

    for (const tab of tabs) {
      tab.addEventListener('click', () => {
        const id = getTabId(tab);
        if (id) activate(id, { focus: false, notify: true });
      });

      tab.addEventListener('keydown', (event) => {
        const currentIndex = tabs.indexOf(tab);
        if (currentIndex === -1) return;

        const isRtl =
          tab.parentElement && window.getComputedStyle(tab.parentElement).direction === 'rtl';

        const prevKeys = [];
        const nextKeys = [];
        if (orientation === 'horizontal' || orientation === 'both') {
          prevKeys.push(isRtl ? 'ArrowRight' : 'ArrowLeft');
          nextKeys.push(isRtl ? 'ArrowLeft' : 'ArrowRight');
        }
        if (orientation === 'vertical' || orientation === 'both') {
          prevKeys.push('ArrowUp');
          nextKeys.push('ArrowDown');
        }

        let targetIndex = -1;
        if (nextKeys.includes(event.key)) {
          targetIndex = (currentIndex + 1) % tabs.length;
        } else if (prevKeys.includes(event.key)) {
          targetIndex = (currentIndex - 1 + tabs.length) % tabs.length;
        } else if (event.key === 'Home') {
          targetIndex = 0;
        } else if (event.key === 'End') {
          targetIndex = tabs.length - 1;
        }

        if (targetIndex === -1) return;
        event.preventDefault();
        const nextId = getTabId(tabs[targetIndex]);
        if (nextId) activate(nextId, { focus: true, notify: true });
      });
    }

    // Support browser Find-in-Page revealing hidden="until-found" panels.
    for (const panel of panels) {
      panel.addEventListener('beforematch', () => {
        const id = getPanelId(panel);
        if (id) activate(id, { focus: false, notify: true });
      });
    }

    return {
      getActiveId: () => activeId,
      activate: (id) => activate(id, { focus: false, notify: true }),
    };
  }

  /**
   * 4. Interactive Break Screen & Signature Wink Timing Simulation.
   */
  function formatCountdown(totalSeconds) {
    const safe = Math.max(0, Math.floor(totalSeconds));
    const minutes = Math.floor(safe / 60);
    const seconds = safe % 60;
    return `${String(minutes).padStart(2, '0')}:${String(seconds).padStart(2, '0')}`;
  }

  function formatSnoozeLabel(rawValue) {
    const value = String(rawValue || '1m').trim().toLowerCase();
    const match = /^(\d+)\s*m$/.exec(value);
    if (match) {
      const count = Number(match[1]);
      return count === 1 ? '1 minute' : `${count} minutes`;
    }
    return value || '1 minute';
  }

  function initBreakDemo(announce) {
    const stage = document.querySelector('[data-wink-break-stage]');
    if (!stage) return { cancel: () => {} };

    const breakPanel = document.querySelector('[data-wink-demo-panel="break"]');
    const overlayLayer = stage.querySelector('.break-overlay-layer');
    const backdrop = document.querySelector('[data-wink-break-backdrop]');
    const bgButtons = Array.from(document.querySelectorAll('[data-wink-bg-mode]'));
    const blurSlider = document.querySelector('[data-wink-blur-slider]');
    const blurValueEl = document.querySelector('[data-wink-blur-value]');
    const messagePresets = Array.from(document.querySelectorAll('[data-wink-message-preset]'));
    const clockToggle = document.querySelector('[data-wink-clock-toggle]');
    const clockEl = document.querySelector('[data-wink-break-clock]');
    const messageEl = document.querySelector('[data-wink-break-message]');
    const timerEl = document.querySelector('[data-wink-break-timer]');
    const warningPill = document.querySelector('[data-wink-warning-pill]');
    const warningTextEl = document.querySelector('[data-wink-warning-text]');
    const startNowBtn = document.querySelector('[data-wink-start-now]');
    const snoozeButtons = Array.from(document.querySelectorAll('[data-wink-snooze]'));
    const startDemoBtn = document.querySelector('[data-wink-start-demo]');
    const resetDemoBtn = document.querySelector('[data-wink-reset-demo]');
    const escapeHintEl = document.querySelector('[data-wink-escape-hint]');
    const skipBreakBtn = document.querySelector('[data-wink-skip-break]');

    const defaultEscapeHint =
      (escapeHintEl && escapeHintEl.textContent.trim()) || 'Press Esc twice to skip';
    const defaultWarningText =
      (warningTextEl && warningTextEl.textContent.trim()) || 'Eye break in 5s…';

    let phase = 'idle';
    let bgMode = stage.dataset.bg === 'image' ? 'image' : 'desktop';
    let blurPoints = blurSlider ? Math.min(80, Math.max(0, Math.round(Number(blurSlider.value) || 0))) : 0;

    let tickIntervalId = 0;
    let deadline = 0;
    let isPointerHeld = false;
    let lastCalmPointerX = null;
    let lastCalmPointerY = null;
    let firstEscapeAt = null;
    let escapeResetTimer = 0;
    let completionTimer = 0;
    let snoozeFeedbackTimer = 0;
    let activityResetTimer = 0;
    let calmActivityMessageUntil = 0;

    // Live local clock formatted using Intl.DateTimeFormat.
    const clockFormatter = new Intl.DateTimeFormat(undefined, {
      hour: 'numeric',
      minute: '2-digit',
    });
    let lastClockString = '';

    function updateClock() {
      if (!clockEl) return;
      const formatted = clockFormatter.format(new Date());
      if (formatted !== lastClockString) {
        lastClockString = formatted;
        clockEl.textContent = formatted;
      }
    }

    function applyClockVisibility() {
      if (!clockEl || !clockToggle) return;
      const visible = Boolean(clockToggle.checked);
      clockEl.hidden = !visible;
      stage.dataset.clock = visible ? 'visible' : 'hidden';
    }

    updateClock();
    applyClockVisibility();
    window.setInterval(updateClock, 15000);

    if (clockToggle) {
      clockToggle.addEventListener('change', applyClockVisibility);
    }

    // Background mode & live 0–80pt blur slider.
    function applyBlur(points) {
      const clamped = Math.min(80, Math.max(0, Math.round(Number(points) || 0)));
      blurPoints = clamped;

      if (blurSlider) {
        blurSlider.value = String(clamped);
        blurSlider.setAttribute('aria-valuetext', clamped === 0 ? 'None' : `${clamped} points`);
      }

      if (blurValueEl) {
        blurValueEl.textContent = clamped === 0 ? 'None' : `${clamped} pt`;
      }

      // Scale 0–80pt smoothly: 0pt is crisp (0px), 80pt is dreamy deep blur (40px on preview canvas).
      const cssBlurPx = clamped === 0 ? '0px' : `${(clamped * 0.5).toFixed(1)}px`;
      if (backdrop) {
        backdrop.style.setProperty('--wink-image-blur', cssBlurPx);
      }
      stage.style.setProperty('--wink-image-blur', cssBlurPx);
    }

    function setBgMode(mode) {
      bgMode = mode === 'image' ? 'image' : 'desktop';
      stage.dataset.bg = bgMode;

      for (const button of bgButtons) {
        const isSelected = button.dataset.winkBgMode === bgMode;
        if (button.getAttribute('role') === 'radio') {
          button.setAttribute('aria-checked', isSelected ? 'true' : 'false');
        } else {
          button.setAttribute('aria-pressed', isSelected ? 'true' : 'false');
        }
        button.dataset.active = isSelected ? 'true' : 'false';
      }

      // Keep blur slider visible and disable it in Blur Desktop mode.
      if (blurSlider) {
        blurSlider.disabled = bgMode !== 'image';
      }

      applyBlur(blurPoints);
    }

    for (const button of bgButtons) {
      button.addEventListener('click', () => {
        setBgMode(button.dataset.winkBgMode);
      });
    }

    if (blurSlider) {
      blurSlider.addEventListener('input', () => {
        applyBlur(blurSlider.value);
      });
    }

    setBgMode(bgMode);

    // Message presets.
    function selectMessagePreset(activeButton) {
      if (!activeButton) return;
      const presetText =
        (activeButton.dataset.winkMessagePreset && activeButton.dataset.winkMessagePreset.trim()) ||
        activeButton.textContent.trim();

      if (messageEl && presetText) {
        messageEl.textContent = presetText;
      }

      for (const button of messagePresets) {
        const isSelected = button === activeButton;
        button.setAttribute('aria-pressed', isSelected ? 'true' : 'false');
        button.dataset.active = isSelected ? 'true' : 'false';
      }
    }

    for (const button of messagePresets) {
      button.addEventListener('click', () => {
        selectMessagePreset(button);
      });
    }

    // Timing flow helpers.
    function setWarningText(text) {
      if (warningTextEl && warningTextEl.textContent !== text) {
        warningTextEl.textContent = text;
      }
    }

    function setTimerText(text) {
      if (timerEl && timerEl.textContent !== text) {
        timerEl.textContent = text;
      }
    }

    function clearEscapeState() {
      firstEscapeAt = null;
      if (escapeResetTimer) {
        window.clearTimeout(escapeResetTimer);
        escapeResetTimer = 0;
      }
      if (escapeHintEl) {
        escapeHintEl.textContent = defaultEscapeHint;
        delete escapeHintEl.dataset.armed;
      }
    }

    function clearFlowTimers() {
      if (tickIntervalId) {
        window.clearInterval(tickIntervalId);
        tickIntervalId = 0;
      }
      if (completionTimer) {
        window.clearTimeout(completionTimer);
        completionTimer = 0;
      }
      if (snoozeFeedbackTimer) {
        window.clearTimeout(snoozeFeedbackTimer);
        snoozeFeedbackTimer = 0;
      }
      if (activityResetTimer) {
        window.clearTimeout(activityResetTimer);
        activityResetTimer = 0;
      }
      calmActivityMessageUntil = 0;
      delete stage.dataset.calmReset;
      delete stage.dataset.snoozed;
      delete stage.dataset.completed;
      clearEscapeState();
    }

    function setPhase(nextPhase) {
      phase = nextPhase;
      stage.dataset.phase = nextPhase;
      const showWarning = nextPhase === 'warning' || nextPhase === 'waiting-calm';
      if (warningPill) {
        warningPill.inert = !showWarning;
      }
      if (overlayLayer) {
        overlayLayer.inert = showWarning;
      }
    }

    function enterIdle() {
      clearFlowTimers();
      setPhase('idle');
      setTimerText(formatCountdown(BREAK_DURATION_SECONDS));
      setWarningText(defaultWarningText);
    }

    function enterResting() {
      clearFlowTimers();
      setPhase('resting');
      updateClock();
      deadline = window.performance.now() + BREAK_DURATION_MS;
      setTimerText(formatCountdown(BREAK_DURATION_SECONDS));
      announce('Eye break started. 20 seconds remaining. Press Escape twice within 2 seconds to skip.');

      tickIntervalId = window.setInterval(() => {
        if (phase !== 'resting') return;
        const remainingMs = deadline - window.performance.now();
        if (remainingMs <= 0) {
          window.clearInterval(tickIntervalId);
          tickIntervalId = 0;
          setTimerText(formatCountdown(0));
          clearEscapeState();
          stage.dataset.completed = 'true';
          announce('Eye break complete');
          completionTimer = window.setTimeout(() => {
            completionTimer = 0;
            enterIdle();
          }, 1200);
          return;
        }
        const remainingSeconds = Math.min(
          BREAK_DURATION_SECONDS,
          Math.max(1, Math.ceil(remainingMs / 1000)),
        );
        setTimerText(formatCountdown(remainingSeconds));
      }, 100);
    }

    function resetCalmDeadline(reason) {
      deadline = window.performance.now() + CALM_DURATION_MS;
      stage.dataset.calmReset = 'true';
      calmActivityMessageUntil = window.performance.now() + 750;
      setWarningText(
        reason === 'held'
          ? 'Mouse button held — waiting for 3s of calm…'
          : 'Activity detected — waiting for 3s of calm…',
      );
      if (activityResetTimer) {
        window.clearTimeout(activityResetTimer);
      }
      activityResetTimer = window.setTimeout(() => {
        activityResetTimer = 0;
        if (!isPointerHeld) {
          delete stage.dataset.calmReset;
        }
      }, 650);
    }

    function enterWaitingCalm() {
      if (tickIntervalId) {
        window.clearInterval(tickIntervalId);
        tickIntervalId = 0;
      }
      setPhase('waiting-calm');
      lastCalmPointerX = null;
      lastCalmPointerY = null;
      calmActivityMessageUntil = 0;
      deadline = window.performance.now() + CALM_DURATION_MS;
      setWarningText('Waiting for 3s of calm…');
      announce('Waiting for 3 seconds of calm before starting break');

      tickIntervalId = window.setInterval(() => {
        if (phase !== 'waiting-calm') return;
        const now = window.performance.now();
        if (isPointerHeld) {
          deadline = now + CALM_DURATION_MS;
          stage.dataset.calmReset = 'true';
          setWarningText('Mouse button held — waiting for 3s of calm…');
          return;
        }

        const remainingMs = deadline - now;
        if (remainingMs <= 0) {
          enterResting();
          return;
        }

        if (now < calmActivityMessageUntil) return;
        const secondsLeft = Math.min(3, Math.max(1, Math.ceil(remainingMs / 1000)));
        setWarningText(`Waiting for ${secondsLeft}s of calm…`);
      }, 100);
    }

    function enterWarning() {
      clearFlowTimers();
      setPhase('warning');
      deadline = window.performance.now() + WARNING_DURATION_MS;
      setWarningText('Eye break in 5s…');
      announce('Eye break in 5 seconds');

      tickIntervalId = window.setInterval(() => {
        if (phase !== 'warning') return;
        const remainingMs = deadline - window.performance.now();
        if (remainingMs <= 0) {
          enterWaitingCalm();
          return;
        }
        const secondsLeft = Math.min(5, Math.max(1, Math.ceil(remainingMs / 1000)));
        setWarningText(`Eye break in ${secondsLeft}s…`);
      }, 100);
    }

    function handleSnooze(rawDuration) {
      const label = formatSnoozeLabel(rawDuration);
      clearFlowTimers();
      setPhase('warning');
      stage.dataset.snoozed = 'true';
      setWarningText(`Snoozed for ${label}`);
      announce(`Break snoozed for ${label}`);

      snoozeFeedbackTimer = window.setTimeout(() => {
        snoozeFeedbackTimer = 0;
        enterIdle();
      }, 1400);
    }

    // Track held mouse buttons inside the stage so held clicks count as activity like real Wink.
    function isWarningControlTarget(target) {
      return (
        target instanceof Element &&
        Boolean(target.closest('[data-wink-start-now], [data-wink-snooze], [data-wink-reset-demo]'))
      );
    }

    stage.addEventListener('pointerdown', (event) => {
      if (isWarningControlTarget(event.target)) return;
      isPointerHeld = true;
      if (phase === 'waiting-calm') {
        resetCalmDeadline('held');
      }
    });

    const releasePointerHold = () => {
      if (!isPointerHeld) return;
      isPointerHeld = false;
      if (phase === 'waiting-calm') {
        deadline = window.performance.now() + CALM_DURATION_MS;
        delete stage.dataset.calmReset;
      }
    };

    window.addEventListener('pointerup', releasePointerHold);
    window.addEventListener('pointercancel', releasePointerHold);
    window.addEventListener('blur', releasePointerHold);

    stage.addEventListener('pointermove', (event) => {
      if (phase !== 'waiting-calm') return;
      if (event.buttons > 0) {
        isPointerHeld = true;
        resetCalmDeadline('held');
        return;
      }
      // Ignore synthetic zero-delta pointermove events from layout updates.
      if (lastCalmPointerX === null || lastCalmPointerY === null) {
        lastCalmPointerX = event.clientX;
        lastCalmPointerY = event.clientY;
        return;
      }
      if (
        Math.abs(event.clientX - lastCalmPointerX) < 2 &&
        Math.abs(event.clientY - lastCalmPointerY) < 2
      ) {
        return;
      }
      lastCalmPointerX = event.clientX;
      lastCalmPointerY = event.clientY;
      resetCalmDeadline('move');
    });

    stage.addEventListener('keydown', (event) => {
      if (phase !== 'waiting-calm') return;
      if (isWarningControlTarget(event.target)) return;
      if (event.key === 'Tab') return;
      resetCalmDeadline('key');
    });

    // Also detect typing within the Break demo panel during calm wait without blocking keyboard controls.
    if (breakPanel) {
      breakPanel.addEventListener('keydown', (event) => {
        if (phase !== 'waiting-calm') return;
        if (stage.contains(event.target)) return;
        if (event.metaKey || event.ctrlKey || event.altKey) return;
        if (event.key.length === 1 && event.key !== ' ') {
          resetCalmDeadline('key');
        }
      });
    }

    // Double-Escape skip during resting (ignores key repeat).
    document.addEventListener('keydown', (event) => {
      if (phase !== 'resting') return;
      if (event.key !== 'Escape') return;
      if (event.repeat) return;

      event.preventDefault();
      const now = window.performance.now();

      if (firstEscapeAt !== null && now - firstEscapeAt <= DOUBLE_ESCAPE_WINDOW_MS) {
        announce('Eye break skipped');
        enterIdle();
        return;
      }

      firstEscapeAt = now;
      if (escapeHintEl) {
        escapeHintEl.textContent = 'Press Escape again within 2s to skip';
        escapeHintEl.dataset.armed = 'true';
      }
      announce('Press Escape again within 2 seconds to skip');

      if (escapeResetTimer) {
        window.clearTimeout(escapeResetTimer);
      }
      escapeResetTimer = window.setTimeout(() => {
        escapeResetTimer = 0;
        clearEscapeState();
      }, DOUBLE_ESCAPE_WINDOW_MS);
    });

    // Wire Break Demo controls.
    if (startDemoBtn) {
      startDemoBtn.addEventListener('click', () => {
        enterWarning();
      });
    }

    if (resetDemoBtn) {
      resetDemoBtn.addEventListener('click', () => {
        enterIdle();
        announce('Break demo reset');
      });
    }

    if (startNowBtn) {
      startNowBtn.addEventListener('click', () => {
        enterResting();
      });
    }

    for (const button of snoozeButtons) {
      button.addEventListener('click', () => {
        handleSnooze(button.dataset.winkSnooze);
      });
    }

    if (skipBreakBtn) {
      skipBreakBtn.addEventListener('click', () => {
        if (phase === 'resting') {
          announce('Eye break skipped');
          enterIdle();
        } else if (phase !== 'idle') {
          enterIdle();
        }
      });
    }

    enterIdle();

    return {
      cancel: enterIdle,
    };
  }

  /**
   * 5. Wellness Card Previews (1.5s visibility + edge-clamped pointer tracking).
   */
  function initWellnessDemo(announce) {
    const stage = document.querySelector('[data-wink-wellness-stage]');
    const card = document.querySelector('[data-wink-wellness-card]');
    if (!stage || !card) return { cancel: () => {} };

    const followToggle = document.querySelector('[data-wink-follow-pointer]');
    const blinkBtn = document.querySelector('[data-wink-preview-blink]');
    const postureBtn = document.querySelector('[data-wink-preview-posture]');
    const iconEl = document.querySelector('[data-wink-wellness-icon]');
    const textEl = document.querySelector('[data-wink-wellness-text]');

    let fadeTimer = 0;
    let hideTimer = 0;
    let isActive = false;
    let isPointerInsideStage = false;
    let pointerPos = null;
    let positionRaf = 0;

    function clearTimers() {
      if (fadeTimer) {
        window.clearTimeout(fadeTimer);
        fadeTimer = 0;
      }
      if (hideTimer) {
        window.clearTimeout(hideTimer);
        hideTimer = 0;
      }
      if (positionRaf) {
        window.cancelAnimationFrame(positionRaf);
        positionRaf = 0;
      }
    }

    function applyCardPosition() {
      positionRaf = 0;
      if (!isActive) return;

      const followEnabled =
        Boolean(followToggle ? followToggle.checked : true) &&
        !reducedMotionQuery.matches &&
        pointerPos !== null;

      if (!followEnabled) {
        card.dataset.position = 'fixed';
        card.style.removeProperty('--wink-card-x');
        card.style.removeProperty('--wink-card-y');
        card.style.removeProperty('transform');
        return;
      }

      const stageRect = stage.getBoundingClientRect();
      const cardWidth = card.offsetWidth || 180;
      const cardHeight = card.offsetHeight || 52;
      const margin = 12;
      const offset = 16;

      let x = pointerPos.x + offset;
      let y = pointerPos.y + offset;

      // Flip neatly when close to the right or bottom stage edge.
      if (x + cardWidth > stageRect.width - margin) {
        x = pointerPos.x - offset - cardWidth;
      }
      if (y + cardHeight > stageRect.height - margin) {
        y = pointerPos.y - offset - cardHeight;
      }

      const maxX = Math.max(margin, stageRect.width - cardWidth - margin);
      const maxY = Math.max(margin, stageRect.height - cardHeight - margin);
      x = Math.min(maxX, Math.max(margin, x));
      y = Math.min(maxY, Math.max(margin, y));

      const px = `${Math.round(x)}px`;
      const py = `${Math.round(y)}px`;
      card.dataset.position = 'pointer';
      card.style.setProperty('--wink-card-x', px);
      card.style.setProperty('--wink-card-y', py);
      card.style.transform = `translate3d(${px}, ${py}, 0)`;
    }

    function schedulePosition() {
      if (!isActive || positionRaf) return;
      positionRaf = window.requestAnimationFrame(applyCardPosition);
    }

    function hideCard() {
      clearTimers();
      isActive = false;
      card.dataset.state = 'hidden';
      card.hidden = true;
      if (!isPointerInsideStage) {
        pointerPos = null;
      }
    }

    function showPreview(kind) {
      const preset = WELLNESS_PRESETS[kind];
      if (!preset) return;

      clearTimers();

      if (iconEl) {
        iconEl.setAttribute('src', preset.icon);
        iconEl.setAttribute('alt', '');
      }
      if (textEl) {
        textEl.textContent = preset.text;
      }

      card.dataset.kind = kind;
      card.hidden = false;
      isActive = true;
      applyCardPosition();

      // Restart entrance smoothly if re-triggered while fading.
      card.dataset.state = 'entering';
      void card.offsetWidth;
      card.dataset.state = 'visible';

      announce(preset.announcement);

      fadeTimer = window.setTimeout(() => {
        fadeTimer = 0;
        card.dataset.state = 'fading';
        const fadeOutMs = reducedMotionQuery.matches ? 140 : 360;
        hideTimer = window.setTimeout(() => {
          hideTimer = 0;
          hideCard();
        }, fadeOutMs);
      }, WELLNESS_VISIBLE_MS);
    }

    function updatePointerFromEvent(event) {
      isPointerInsideStage = true;
      const rect = stage.getBoundingClientRect();
      pointerPos = {
        x: event.clientX - rect.left,
        y: event.clientY - rect.top,
      };
      if (isActive) {
        schedulePosition();
      }
    }

    stage.addEventListener('pointerenter', updatePointerFromEvent);
    stage.addEventListener('pointermove', updatePointerFromEvent);
    stage.addEventListener('pointerleave', () => {
      isPointerInsideStage = false;
      if (!isActive) {
        pointerPos = null;
      }
    });

    if (followToggle) {
      followToggle.addEventListener('change', () => {
        if (isActive) applyCardPosition();
      });
    }

    onMediaQueryChange(reducedMotionQuery, () => {
      if (isActive) applyCardPosition();
    });

    if (blinkBtn) {
      blinkBtn.addEventListener('click', () => showPreview('blink'));
    }

    if (postureBtn) {
      postureBtn.addEventListener('click', () => showPreview('posture'));
    }

    hideCard();

    return {
      cancel: hideCard,
    };
  }

  /**
   * 7. Progressive Latest Release Check (silent offline fallback, 4s timeout).
   */
  async function checkLatestRelease() {
    const versionTargets = Array.from(document.querySelectorAll('[data-wink-version]'));
    if (versionTargets.length === 0 || typeof window.fetch !== 'function') return;

    const controller = typeof window.AbortController === 'function' ? new window.AbortController() : null;
    const timeoutId = controller
      ? window.setTimeout(() => controller.abort(), RELEASE_TIMEOUT_MS)
      : 0;

    try {
      const fetchOptions = {
        headers: { Accept: 'application/vnd.github+json' },
        priority: 'low',
      };
      if (controller) {
        fetchOptions.signal = controller.signal;
      }

      const response = await window.fetch(LATEST_RELEASE_URL, fetchOptions);
      if (!response.ok) return;

      const payload = await response.json();
      const tag = payload && typeof payload.tag_name === 'string' ? payload.tag_name.trim() : '';
      if (!RELEASE_VERSION_PATTERN.test(tag)) return;

      for (const el of versionTargets) {
        el.textContent = tag;
      }
    } catch {
      // Fail silently offline or on rate limits with zero console noise.
    } finally {
      if (timeoutId) {
        window.clearTimeout(timeoutId);
      }
    }
  }

  /**
   * Initialize all interactive Wink site behaviors.
   */
  function init() {
    const announce = createAnnouncer();

    initThemeSwitcher(announce);
    initCopyButtons(announce);

    const breakDemo = initBreakDemo(announce);
    const wellnessDemo = initWellnessDemo(announce);

    // 3. Interactive Demo Tabs (break | wellness | settings)
    initTabGroup({
      tabs: Array.from(document.querySelectorAll('[data-wink-demo-tab]')),
      panels: Array.from(document.querySelectorAll('[data-wink-demo-panel]')),
      getTabId: (tab) => tab.dataset.winkDemoTab,
      getPanelId: (panel) => panel.dataset.winkDemoPanel,
      orientation: 'horizontal',
      onChange: (nextId, previousId) => {
        if (previousId === 'break' && nextId !== 'break') {
          breakDemo.cancel();
        }
        if (previousId === 'wellness' && nextId !== 'wellness') {
          wellnessDemo.cancel();
        }
      },
    });

    // 6. Settings Window Sidebar Preview (7 native sections in order)
    initTabGroup({
      tabs: Array.from(document.querySelectorAll('[data-wink-settings-tab]')),
      panels: Array.from(document.querySelectorAll('[data-wink-settings-pane]')),
      getTabId: (tab) => tab.dataset.winkSettingsTab,
      getPanelId: (panel) => panel.dataset.winkSettingsPane,
      orientation: 'both',
    });

    // 7. Non-blocking latest release check
    void checkLatestRelease();
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init, { once: true });
  } else {
    init();
  }
})();
