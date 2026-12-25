(() => {
  const t = (key, vars) => (window.OpenUUI18n ? window.OpenUUI18n.t(key, vars) : key);
  const getSelfHostPrompt = () => t("self_host_prompt");

  const reducedMotionMq = window.matchMedia("(prefers-reduced-motion: reduce)");
  // Must match the ≤640px breakpoint in styles.css that swaps the live demo for a static image.
  const staticStageMq = window.matchMedia("(max-width: 640px)");

  function onMqChange(mq, fn) {
    if (typeof mq.addEventListener === "function") mq.addEventListener("change", fn);
    else if (typeof mq.addListener === "function") mq.addListener(fn);
  }

  // 1. Footer service status pill (silent /health probe)
  const health = { state: "checking", ms: null };

  function renderHealthStatus() {
    const el = document.getElementById("footer-health");
    const txt = document.getElementById("footer-health-text");
    if (!el || !txt) return;
    el.dataset.state = health.state;
    if (health.state === "ok") {
      txt.textContent = t("footer.health_ok");
      el.title = t("footer.health_ok_title", { ms: health.ms });
    } else if (health.state === "down") {
      txt.textContent = t("footer.health_down");
      el.title = t("footer.health_down_title");
    } else {
      txt.textContent = t("footer.health");
      el.removeAttribute("title");
    }
  }

  async function checkHealth() {
    const t0 = performance.now();
    const ctrl = typeof AbortController !== "undefined" ? new AbortController() : null;
    const timeout = ctrl ? setTimeout(() => ctrl.abort(), 6000) : null;
    try {
      const resp = await fetch("/health", { cache: "no-store", signal: ctrl ? ctrl.signal : undefined });
      const data = resp.ok ? await resp.json() : null;
      if (data && data.status === "ok") {
        health.state = "ok";
        health.ms = Math.max(1, Math.round(performance.now() - t0));
      } else {
        health.state = "down";
      }
    } catch {
      health.state = "down";
    } finally {
      if (timeout) clearTimeout(timeout);
    }
    renderHealthStatus();
  }

  // 2. Choreographed Mac desktop demo
  function initDesktopStage() {
    const bezel = document.getElementById("mac-bezel");
    const stageViewport = document.getElementById("mac-stage-viewport");
    const wallpaper = document.getElementById("mac-wallpaper");
    const activeApp = document.getElementById("mac-active-name");
    const connectedTag = document.getElementById("mac-connected-tag");
    const segs = Array.from(document.querySelectorAll(".seg-item"));
    const wins = document.querySelectorAll(".desk-area .app-win[data-win]");
    const dockIcons = document.querySelectorAll(".dock-app[data-win]");

    const stepsSingleWrap = document.getElementById("story-steps-single");
    const stepsLegacyWrap = document.getElementById("story-steps-legacy");
    const singlePills = document.querySelectorAll("#story-steps-single .story-pill");
    const legacyPills = document.querySelectorAll("#story-steps-legacy .story-pill");

    // OpenUU launcher (steps 0–1)
    const winOpenUU = document.getElementById("win-openuu");
    const winChat = document.getElementById("win-chat");
    const ouuConnectPane = document.getElementById("ouu-connect-pane");
    const ouuPickerPane = document.getElementById("ouu-picker-pane");
    const ouuCodeBox = document.getElementById("ouu-code-box");
    const ouuCodeText = document.getElementById("ouu-code-text");
    const ouuCodeCaret = document.getElementById("ouu-code-caret");
    const ouuPwdBox = document.getElementById("ouu-pwd-box");
    const ouuPwdText = document.getElementById("ouu-pwd-text");
    const ouuPwdCaret = document.getElementById("ouu-pwd-caret");
    const ouuConnectBtn = document.getElementById("ouu-connect-btn");
    const ouuConnectLabel = document.getElementById("ouu-connect-label");
    const ouuPullWxBtn = document.getElementById("ouu-pull-wx-btn");

    // Drag, chat & notes (steps 2–3)
    const cursor = document.getElementById("demo-cursor");
    const ghost = document.getElementById("drag-ghost");
    const finderPhotoRow = document.getElementById("finder-photo-row");
    const wxDropZone = document.getElementById("wx-drop-zone");
    const wxDropMask = document.getElementById("wx-drop-mask");
    const wxSentPhoto = document.getElementById("wx-sent-photo");
    const wxSentText = document.getElementById("wx-sent-text");
    const wxSidebarPreview = document.getElementById("wx-sidebar-preview");
    const todoChk = document.getElementById("todo-photo-chk");
    const todoLine = document.getElementById("todo-photo-line");
    const dockWxBtn = document.getElementById("dock-wx-btn");
    const dockUnread = document.getElementById("dock-unread-dot");

    // Legacy pain points
    const legacyTinyTarget = document.getElementById("legacy-tiny-target");
    const legacySecondDock = document.getElementById("legacy-second-dock");
    const legacyLocalNotes = document.getElementById("legacy-local-notes");
    const legacyToast = document.getElementById("legacy-pain-toast");

    if (!wallpaper || !cursor) return;

    let timers = [];
    let currentMode = "single";
    let lastStageKey = "";
    let inView = true;
    let pageVisible = !document.hidden;

    // Animation only runs when motion is allowed, the live demo is displayed,
    // it is on screen, and the tab is visible.
    function motionAllowed() {
      return !reducedMotionMq.matches && !staticStageMq.matches;
    }

    function canAnimate() {
      return motionAllowed() && inView && pageVisible;
    }

    function updateStageScale() {
      if (!stageViewport || !wallpaper) return;
      const availW = stageViewport.clientWidth;
      const key = `${availW}:${currentMode}`;
      if (key === lastStageKey) return;
      lastStageKey = key;

      const designW = 960;
      if (availW > 0 && availW < designW) {
        const s = availW / designW;
        wallpaper.style.width = `${designW}px`;
        wallpaper.style.transform = `scale(${s})`;
        wallpaper.style.transformOrigin = "top left";
        stageViewport.style.height = `${Math.round(wallpaper.offsetHeight * s)}px`;
        stageViewport.style.aspectRatio = "auto";
      } else {
        wallpaper.style.width = "";
        wallpaper.style.transform = "";
        wallpaper.style.transformOrigin = "";
        stageViewport.style.height = "";
        stageViewport.style.aspectRatio = "";
      }
    }

    updateStageScale();
    if (stageViewport && typeof ResizeObserver !== "undefined") {
      new ResizeObserver(() => requestAnimationFrame(updateStageScale)).observe(stageViewport);
    } else {
      window.addEventListener("resize", updateStageScale);
    }

    function clearTimers() {
      timers.forEach((id) => clearTimeout(id));
      timers = [];
    }

    function after(ms, fn) {
      const id = setTimeout(fn, ms);
      timers.push(id);
    }

    function focusWin(key) {
      wins.forEach((w) => {
        const match = w.getAttribute("data-win") === key;
        w.classList.toggle("is-focused", match);
        if (match && activeApp) {
          activeApp.textContent = w.getAttribute("data-label") || "OpenUU";
        }
      });
      dockIcons.forEach((d) => {
        d.classList.toggle("active", d.getAttribute("data-win") === key);
      });
    }

    function getRelativePos(el, rx = 0.5, ry = 0.5) {
      if (!el) return { x: 440, y: 220 };
      const base = wallpaper.getBoundingClientRect();
      const r = el.getBoundingClientRect();
      if (r.width === 0 && r.height === 0) return { x: 440, y: 220 };
      const scale = base.width / (wallpaper.offsetWidth || base.width) || 1;
      return {
        x: Math.round((r.left - base.left + r.width * rx) / scale),
        y: Math.round((r.top - base.top + r.height * ry) / scale),
      };
    }

    function moveCursorTo(el, rx = 0.5, ry = 0.5) {
      const { x, y } = getRelativePos(el, rx, ry);
      cursor.style.transform = `translate3d(${x}px, ${y}px, 0)`;
      return { x, y };
    }

    function clickPulse() {
      cursor.classList.remove("clicking");
      void cursor.offsetWidth;
      cursor.classList.add("clicking");
    }

    function setSingleStep(idx) {
      singlePills.forEach((p, i) => p.classList.toggle("active", i === idx));
    }

    function setLegacyStep(idx) {
      legacyPills.forEach((p, i) => p.classList.toggle("active", i === idx));
    }

    // Drop any mid-animation overlays when the loop is interrupted.
    function settleTransient() {
      if (ghost) ghost.classList.remove("dragging");
      if (finderPhotoRow) finderPhotoRow.classList.remove("dragging-src");
      if (wxDropMask) wxDropMask.classList.remove("over");
      if (legacyToast) legacyToast.classList.remove("show");
    }

    function resetToStep0State() {
      if (ghost) {
        ghost.style.transition = "none";
        ghost.classList.remove("dragging");
      }
      if (finderPhotoRow) finderPhotoRow.classList.remove("dragging-src");
      if (wxDropMask) wxDropMask.classList.remove("over");
      if (wxSentPhoto) wxSentPhoto.classList.remove("sent");
      if (wxSentText) wxSentText.classList.remove("sent");
      if (wxSidebarPreview) wxSidebarPreview.textContent = t("wx.preview_init");
      if (todoChk) todoChk.classList.remove("done");
      if (todoLine) todoLine.classList.remove("completed-line");
      if (legacyToast) legacyToast.classList.remove("show");

      if (winOpenUU) winOpenUU.classList.remove("win-minimized");
      if (winChat) winChat.classList.add("win-unopened");
      if (ouuConnectPane) ouuConnectPane.classList.remove("hidden-pane");
      if (ouuPickerPane) ouuPickerPane.classList.add("hidden-pane");

      if (ouuCodeBox) ouuCodeBox.classList.remove("typing-focus");
      if (ouuPwdBox) ouuPwdBox.classList.remove("typing-focus");
      if (ouuCodeText) ouuCodeText.innerHTML = `<span class="ouu-placeholder">${t("ouu.code_ph")}</span>`;
      if (ouuPwdText) ouuPwdText.innerHTML = `<span class="ouu-placeholder">${t("ouu.pwd_ph")}</span>`;
      if (ouuCodeCaret) ouuCodeCaret.hidden = true;
      if (ouuPwdCaret) ouuPwdCaret.hidden = true;
      if (ouuConnectBtn) ouuConnectBtn.classList.remove("pressed");
      if (ouuConnectLabel) ouuConnectLabel.textContent = t("ouu.connect_btn");

      if (connectedTag) connectedTag.textContent = t("mac.connected_1");
      if (dockWxBtn) dockWxBtn.classList.add("dock-hidden");
      if (dockUnread) dockUnread.classList.add("cleared");
    }

    // Final frame of the single-window story, shown when not animating.
    function applyStaticState() {
      clearTimers();
      settleTransient();
      cursor.style.opacity = "0";
      if (currentMode === "legacy") {
        setLegacyStep(0);
        if (activeApp) activeApp.textContent = t("legacy.active_name");
        return;
      }
      setSingleStep(3);
      if (winOpenUU) winOpenUU.classList.add("win-minimized");
      if (winChat) winChat.classList.remove("win-unopened");
      if (dockWxBtn) dockWxBtn.classList.remove("dock-hidden");
      if (dockUnread) dockUnread.classList.add("cleared");
      if (wxSentPhoto) wxSentPhoto.classList.add("sent");
      if (wxSentText) wxSentText.classList.add("sent");
      if (wxSidebarPreview) wxSidebarPreview.textContent = t("wx.preview_sent");
      if (todoChk) todoChk.classList.add("done");
      if (todoLine) todoLine.classList.add("completed-line");
      if (connectedTag) connectedTag.textContent = t("mac.connected_2");
      focusWin("chat");
    }

    // 4-step loop: connect -> pull chat window -> drag photo -> check to-do
    function runSingleLoop() {
      clearTimers();
      if (currentMode !== "single" || !canAnimate()) return;

      resetToStep0State();
      setSingleStep(0);
      focusWin("openuu");
      cursor.style.opacity = "1";

      // STEP 0: type code & password, click Connect
      after(250, () => {
        moveCursorTo(ouuCodeBox, 0.45, 0.5);
      });

      after(900, () => {
        clickPulse();
        if (ouuCodeBox) ouuCodeBox.classList.add("typing-focus");
        if (ouuCodeText) ouuCodeText.textContent = "";
        if (ouuCodeCaret) ouuCodeCaret.hidden = false;
      });

      const codeParts = (t("demo.code") || "996 007 886").split(/\s+/);
      const codeP1 = codeParts[0] || "996";
      const codeP2 = codeParts[1] ? `${codeP1} ${codeParts[1]}` : codeP1;
      const codeP3 = codeParts[2] ? `${codeP2} ${codeParts[2]}` : codeP2;

      after(1180, () => {
        if (ouuCodeText) ouuCodeText.textContent = codeP1;
      });
      after(1460, () => {
        if (ouuCodeText) ouuCodeText.textContent = codeP2;
      });
      after(1740, () => {
        if (ouuCodeText) ouuCodeText.textContent = codeP3;
      });

      after(2050, () => {
        moveCursorTo(ouuPwdBox, 0.42, 0.5);
      });

      after(2600, () => {
        clickPulse();
        if (ouuCodeBox) ouuCodeBox.classList.remove("typing-focus");
        if (ouuCodeCaret) ouuCodeCaret.hidden = true;
        if (ouuPwdBox) ouuPwdBox.classList.add("typing-focus");
        if (ouuPwdText) ouuPwdText.textContent = "•••";
        if (ouuPwdCaret) ouuPwdCaret.hidden = false;
      });

      after(2950, () => {
        if (ouuPwdText) ouuPwdText.textContent = "••••••";
      });

      after(3250, () => {
        if (ouuPwdBox) ouuPwdBox.classList.remove("typing-focus");
        if (ouuPwdCaret) ouuPwdCaret.hidden = true;
        moveCursorTo(ouuConnectBtn, 0.5, 0.5);
      });

      after(3900, () => {
        clickPulse();
        if (ouuConnectBtn) ouuConnectBtn.classList.add("pressed");
        if (ouuConnectLabel) ouuConnectLabel.textContent = t("ouu.connecting_btn");
      });

      // STEP 1: connected, pull the chat app out as its own window
      after(4450, () => {
        setSingleStep(1);
        if (connectedTag) connectedTag.textContent = t("mac.connected_2");
        if (ouuConnectPane) ouuConnectPane.classList.add("hidden-pane");
        if (ouuPickerPane) ouuPickerPane.classList.remove("hidden-pane");
      });

      after(5050, () => {
        moveCursorTo(ouuPullWxBtn, 0.5, 0.5);
      });

      after(5900, () => {
        clickPulse();
        if (winOpenUU) winOpenUU.classList.add("win-minimized");
        if (winChat) winChat.classList.remove("win-unopened");
        if (dockWxBtn) dockWxBtn.classList.remove("dock-hidden");
        focusWin("chat");
      });

      // STEP 2: drag the photo from the office Finder into the home chat
      let dragGrabOffset = { x: 42, y: 16 };
      let dragDestPos = { x: 440, y: 220 };
      after(6900, () => {
        setSingleStep(2);
        moveCursorTo(finderPhotoRow, 0.42, 0.55);
      });

      after(7750, () => {
        focusWin("files");
        clickPulse();
        const start = getRelativePos(finderPhotoRow, 0.42, 0.55);
        if (finderPhotoRow) finderPhotoRow.classList.add("dragging-src");
        if (ghost) {
          const ghostW = ghost.offsetWidth || 190;
          const ghostH = ghost.offsetHeight || 32;
          const stageW = wallpaper.clientWidth || 960;
          const startX = Math.max(12, Math.min(Math.round(start.x - 42), stageW - ghostW - 12));
          const startY = Math.round(start.y - ghostH / 2);
          dragGrabOffset = { x: start.x - startX, y: start.y - startY };

          ghost.style.transition = "none";
          ghost.style.transform = `translate3d(${startX}px, ${startY}px, 0) scale(0.92)`;
          void ghost.offsetWidth;
          ghost.style.transition = "transform 0.22s ease-out, opacity 0.16s ease";
          ghost.style.transform = `translate3d(${startX}px, ${startY}px, 0) scale(1) rotate(-2deg)`;
          ghost.classList.add("dragging");
        }
      });

      after(8050, () => {
        const dest = moveCursorTo(wxDropZone, 0.52, 0.48);
        if (ghost) {
          const ghostW = ghost.offsetWidth || 190;
          const stageW = wallpaper.clientWidth || 960;
          const destX = Math.max(12, Math.min(Math.round(dest.x - dragGrabOffset.x), stageW - ghostW - 12));
          const destY = Math.round(dest.y - dragGrabOffset.y);
          dragDestPos = { x: destX, y: destY };
          ghost.style.transition = "transform 0.82s cubic-bezier(0.25, 1, 0.35, 1), opacity 0.18s ease";
          ghost.style.transform = `translate3d(${destX}px, ${destY}px, 0) scale(1) rotate(-2deg)`;
        }
        if (wxDropMask) wxDropMask.classList.add("over");
      });

      after(9050, () => {
        clickPulse();
        if (finderPhotoRow) finderPhotoRow.classList.remove("dragging-src");
        if (ghost) {
          ghost.style.transition = "transform 0.18s ease-in, opacity 0.18s ease";
          ghost.style.transform = `translate3d(${dragDestPos.x}px, ${dragDestPos.y}px, 0) scale(0.92)`;
          ghost.classList.remove("dragging");
        }
        if (wxDropMask) wxDropMask.classList.remove("over");
        focusWin("chat");
        if (wxSentPhoto) wxSentPhoto.classList.add("sent");
        if (wxSidebarPreview) wxSidebarPreview.textContent = t("wx.preview_img");
      });

      after(9700, () => {
        if (wxSentText) wxSentText.classList.add("sent");
        if (wxSidebarPreview) wxSidebarPreview.textContent = t("wx.preview_sent");
      });

      // STEP 3: check off the local to-do
      after(10650, () => {
        setSingleStep(3);
        moveCursorTo(todoChk, 0.5, 0.5);
      });

      after(11550, () => {
        clickPulse();
        focusWin("notes");
        if (todoChk) todoChk.classList.add("done");
        if (todoLine) todoLine.classList.add("completed-line");
      });

      after(13850, runSingleLoop);
    }

    function showLegacyToast(text, targetEl, offsetY = -38) {
      if (!legacyToast || !targetEl) return;
      const pos = getRelativePos(targetEl, 0.5, 0.35);
      const clampedX = Math.max(24, Math.min(pos.x - 120, wallpaper.clientWidth - 300));
      const clampedY = Math.max(44, pos.y + offsetY);
      legacyToast.textContent = text;
      legacyToast.style.left = `${clampedX}px`;
      legacyToast.style.top = `${clampedY}px`;
      legacyToast.classList.add("show");
    }

    function runLegacyLoop() {
      clearTimers();
      if (currentMode !== "legacy" || !canAnimate()) return;

      settleTransient();
      if (activeApp) activeApp.textContent = t("legacy.active_name");
      cursor.style.opacity = "1";

      setLegacyStep(0);
      after(200, () => {
        moveCursorTo(legacyTinyTarget, 0.28, 0.36);
      });
      after(1000, () => {
        clickPulse();
        showLegacyToast(t("legacy.toast_0"), legacyTinyTarget, -18);
      });

      after(2800, () => {
        setLegacyStep(1);
        moveCursorTo(legacySecondDock, 0.5, 0.5);
      });
      after(3600, () => {
        clickPulse();
        showLegacyToast(t("legacy.toast_1"), legacySecondDock, -46);
      });

      after(5400, () => {
        setLegacyStep(2);
        moveCursorTo(legacyLocalNotes, 0.35, 0.42);
      });
      after(6200, () => {
        clickPulse();
        showLegacyToast(t("legacy.toast_2"), legacyLocalNotes, -16);
      });

      after(8200, runLegacyLoop);
    }

    // Start (or restart) the loop for the current mode, or settle into a
    // static frame when motion is not allowed. Merely being off-screen or in
    // a hidden tab just pauses timers; the loop restarts cleanly on return.
    function startLoop() {
      if (!motionAllowed()) {
        applyStaticState();
        return;
      }
      if (!canAnimate()) {
        clearTimers();
        return;
      }
      if (currentMode === "single") runSingleLoop();
      else runLegacyLoop();
    }

    function resumeLater(ms = 5000) {
      clearTimers();
      if (canAnimate()) after(ms, startLoop);
    }

    function switchMode(mode) {
      currentMode = mode;
      segs.forEach((s) => {
        const active = s.getAttribute("data-mode") === mode;
        s.classList.toggle("active", active);
        s.setAttribute("aria-selected", active ? "true" : "false");
        s.tabIndex = active ? 0 : -1;
      });
      wallpaper.setAttribute("data-mode", mode);
      if (stepsSingleWrap) stepsSingleWrap.hidden = mode !== "single";
      if (stepsLegacyWrap) stepsLegacyWrap.hidden = mode !== "legacy";
      updateStageScale();
      settleTransient();
      startLoop();
    }

    // Visitors can explore: Dock icons and windows focus on click, then the
    // story resumes after a short idle period.
    dockIcons.forEach((d) => {
      d.addEventListener("click", () => {
        const key = d.getAttribute("data-win");
        if (!key) return;
        if (currentMode === "legacy") {
          switchMode("single");
          return;
        }
        settleTransient();
        if (key === "openuu") {
          if (winOpenUU) winOpenUU.classList.remove("win-minimized");
          if (winChat) winChat.classList.add("win-unopened");
        } else if (key === "chat") {
          if (winOpenUU) winOpenUU.classList.add("win-minimized");
          if (winChat) winChat.classList.remove("win-unopened");
        }
        focusWin(key);
        resumeLater();
      });
    });

    wins.forEach((w) => {
      w.addEventListener("click", () => {
        if (currentMode !== "single") return;
        const key = w.getAttribute("data-win");
        if (!key || w.classList.contains("is-focused")) return;
        settleTransient();
        focusWin(key);
        resumeLater();
      });
    });

    segs.forEach((btn, idx) => {
      btn.addEventListener("click", () => {
        switchMode(btn.getAttribute("data-mode") || "single");
      });
      btn.addEventListener("keydown", (e) => {
        if (e.key !== "ArrowLeft" && e.key !== "ArrowRight") return;
        e.preventDefault();
        const next = segs[(idx + (e.key === "ArrowRight" ? 1 : segs.length - 1)) % segs.length];
        switchMode(next.getAttribute("data-mode") || "single");
        next.focus();
      });
    });

    if (bezel && typeof IntersectionObserver !== "undefined") {
      new IntersectionObserver(
        (entries) => {
          const visible = entries.some((e) => e.isIntersecting);
          if (visible === inView) return;
          inView = visible;
          startLoop();
        },
        { threshold: 0.12 }
      ).observe(bezel);
    }

    document.addEventListener("visibilitychange", () => {
      pageVisible = !document.hidden;
      startLoop();
    });

    onMqChange(reducedMotionMq, startLoop);
    onMqChange(staticStageMq, startLoop);

    window.addEventListener("openuu:langchange", () => {
      lastStageKey = "";
      updateStageScale();
      startLoop();
    });

    startLoop();
  }

  // 3. Auto-detect visitor OS for the primary download button
  let detectedOS = "macos";
  let isArmLinux = false;
  // Browsers on Apple Silicon still report "MacIntel", so the Apple Silicon .dmg stays
  // primary unless User-Agent Client Hints explicitly report an x86 CPU.
  let isIntelMac = false;

  function heroDownloadRole() {
    if (detectedOS === "linux" && isArmLinux) return "linux-arm64";
    if (detectedOS === "macos" && isIntelMac) return "macos-intel";
    return detectedOS;
  }

  function renderOSButtons() {
    document.querySelectorAll(".dl-box[data-os]").forEach((box) => {
      const match = box.getAttribute("data-os") === detectedOS;
      box.classList.toggle("recommended", match);
      const tag = box.querySelector(".rec-tag");
      if (tag) tag.hidden = !match;
      const btn = box.querySelector("a.btn");
      if (btn) {
        btn.classList.toggle("btn-primary", match);
        btn.classList.toggle("btn-secondary", !match);
      }
    });

    const heroBtn = document.getElementById("hero-dl-btn");
    const heroLabel = document.getElementById("hero-dl-label");
    if (heroBtn && heroLabel) {
      heroLabel.textContent = t(`hero.dl.${detectedOS}`);
      const dlRole = heroDownloadRole();
      heroBtn.setAttribute("data-dl-role", dlRole);
      const target = document.querySelector(`a[data-dl-link="${dlRole}"]`);
      if (target) {
        heroBtn.href = target.href;
        // Store listings (App Store) open in a new tab; direct downloads stay in place.
        if (target.target === "_blank") {
          heroBtn.target = "_blank";
          heroBtn.rel = target.rel || "noopener noreferrer";
        } else {
          heroBtn.removeAttribute("target");
          heroBtn.removeAttribute("rel");
        }
      }
    }

    // When the Web client is already the primary action, don't repeat it.
    const heroWebBtn = document.getElementById("hero-web-btn");
    if (heroWebBtn) heroWebBtn.hidden = detectedOS === "web";

    const heroMoreLink = document.getElementById("hero-more-link");
    if (heroMoreLink) {
      if (detectedOS === "web") heroMoreLink.textContent = t("hero.more.web");
      else if (detectedOS === "macos" || detectedOS === "windows" || detectedOS === "linux")
        heroMoreLink.textContent = t("hero.more.desktop");
      else heroMoreLink.textContent = t("hero.more.mobile");
    }

    document.querySelectorAll(".plat-chip[data-plat]").forEach((chip) => {
      chip.classList.toggle("is-current", chip.getAttribute("data-plat") === detectedOS);
    });
  }

  function detectOS() {
    const ua = navigator.userAgent || "";
    const platform = (navigator.userAgentData && navigator.userAgentData.platform) || navigator.platform || "";
    const isIOS =
      /iPad|iPhone|iPod/i.test(ua) ||
      (platform === "MacIntel" && navigator.maxTouchPoints > 1);
    const isAndroid = /Android/i.test(ua);
    const isChromeOS = /CrOS/i.test(ua) || /Chrome OS/i.test(platform);
    const isWindows = /Win/i.test(platform) || /Windows NT/i.test(ua);
    const isMac = /Mac/i.test(platform) || /Macintosh|Mac OS X/i.test(ua);
    // Go by the UA string only: navigator.platform can also say "Linux" on mobile
    // systems that cannot install a .deb, and those belong on the Web client.
    const isLinux =
      !isAndroid && !isChromeOS && /Linux|X11|Ubuntu|Debian|Fedora|Mint/i.test(ua);
    isArmLinux = isLinux && /\b(aarch64|arm64)\b/i.test(`${ua} ${platform}`);

    // ChromeOS and anything unrecognised get the zero-install Web client.
    if (isAndroid) detectedOS = "android";
    else if (isIOS) detectedOS = "ios";
    else if (isChromeOS) detectedOS = "web";
    else if (isWindows) detectedOS = "windows";
    else if (isMac) detectedOS = "macos";
    else if (isLinux) detectedOS = "linux";
    else detectedOS = "web";

    renderOSButtons();
    refineArchitecture();
  }

  // Chromium freezes the UA string to x86_64 on Linux and Intel on macOS, so ask
  // User-Agent Client Hints for the real CPU architecture where available.
  function refineArchitecture() {
    const uad = navigator.userAgentData;
    if (detectedOS !== "linux" && detectedOS !== "macos") return;
    if (!uad || typeof uad.getHighEntropyValues !== "function") return;
    uad
      .getHighEntropyValues(["architecture"])
      .then(({ architecture }) => {
        if (!architecture) return;
        if (detectedOS === "linux") isArmLinux = architecture === "arm";
        else isIntelMac = architecture === "x86";
        renderOSButtons();
      })
      .catch(() => {});
  }

  // 4. Windows build can lag behind other platforms; say so on the card.
  const versionFromUrl = (url) => {
    const m = /\/(?:download|r2)\/(v\d+\.\d+\.\d+[^/]*)\//.exec(url || "");
    return m ? m[1] : null;
  };

  let latestVer = null;
  let winFallbackVer = null;

  function initWinFallback() {
    const verEl = document.querySelector("[data-ver]");
    latestVer = verEl ? verEl.textContent.trim() : null;
    const winLink = document.querySelector('a[data-dl-link="windows"]');
    winFallbackVer = winLink ? versionFromUrl(winLink.href) : null;
    renderWinFallback();
  }

  function renderWinFallback() {
    const note = document.getElementById("win-fallback-note");
    if (!note) return;
    const show = Boolean(winFallbackVer && latestVer && winFallbackVer !== latestVer);
    note.hidden = !show;
    if (show) note.textContent = t("dl.win_fallback", { ver: winFallbackVer, latest: latestVer });
  }

  // 5. Download URLs and star count load independently, so a slow or
  //    rate-limited GitHub API never delays download link resolution.
  async function fetchJson(url, opts) {
    const resp = await fetch(url, opts).catch(() => null);
    if (!resp || !resp.ok) return null;
    return resp.json().catch(() => null);
  }

  async function syncStars() {
    const repo = await fetchJson("https://api.github.com/repos/onekb/OpenUU", {
      headers: { Accept: "application/vnd.github+json" },
    });
    const stars = Number(repo && repo.stargazers_count);
    if (!Number.isFinite(stars) || stars <= 0) return;
    const formatted = stars >= 1000 ? `${(stars / 1000).toFixed(1)}k` : String(stars);
    document.querySelectorAll("[data-gh-stars]").forEach((el) => {
      el.textContent = `★ ${formatted}`;
      el.hidden = false;
    });
  }

  function pickMirrorUrl(asset, preferredMirrorId) {
    if (!asset) return null;
    const mirrors = Array.isArray(asset.download_urls) ? asset.download_urls : [];
    if (preferredMirrorId) {
      const hit = mirrors.find((m) => m && m.id === preferredMirrorId && m.url);
      if (hit) return hit.url;
    }
    return asset.browser_download_url || (mirrors[0] && mirrors[0].url) || null;
  }

  // OpenUU Nano ships on its own tag, so its links follow the chosen mirror but are
  // never resolved from the main latest-release payload.
  const NANO_TAG = "v0.1.0-nano.1";
  function nanoAsset(arch) {
    const name = `OpenUU-Nano-${NANO_TAG}-macOS-${arch}.dmg`;
    const mirrors = [
      { id: "r2", url: `https://openuu.1kb.ren/v1/r2/${NANO_TAG}/${name}` },
      { id: "cf_proxy", url: `https://openuu.1kb.ren/v1/download/${NANO_TAG}/${name}` },
      { id: "github", url: `https://github.com/onekb/OpenUU/releases/download/${NANO_TAG}/${name}` },
    ];
    return { name, browser_download_url: mirrors[0].url, download_urls: mirrors };
  }
  const NANO_ASSETS = { "nano-arm64": nanoAsset("arm64"), "nano-x86_64": nanoAsset("x86_64") };

  function applyDownloadLinks(map, preferredMirrorId) {
    const heroBtn = document.getElementById("hero-dl-btn");
    Object.entries({ ...map, ...NANO_ASSETS }).forEach(([k, asset]) => {
      const url = pickMirrorUrl(asset, preferredMirrorId);
      if (!url) return;
      document.querySelectorAll(`a[data-dl-link="${k}"]`).forEach((a) => {
        a.href = url;
        // Browsers ignore `download` on cross-origin URLs, so only keep it same-origin.
        if (a.hasAttribute("download")) a.dataset.dlDownload = "1";
        if (a.dataset.dlDownload !== "1") return;
        if (new URL(url, window.location.href).origin === window.location.origin) {
          a.setAttribute("download", asset.name || "");
        } else {
          a.removeAttribute("download");
        }
      });
      if (heroBtn && heroBtn.getAttribute("data-dl-role") === k) heroBtn.href = url;
    });
  }

  async function probeMirror(mirror, useRange) {
    const ctrl = typeof AbortController !== "undefined" ? new AbortController() : null;
    const timer = ctrl ? setTimeout(() => ctrl.abort(), 4500) : null;
    const t0 = performance.now();
    try {
      const isGithub = mirror.id === "github";
      const opts = {
        method: "GET",
        cache: "no-store",
        signal: ctrl ? ctrl.signal : undefined,
      };
      if (isGithub) {
        opts.mode = "no-cors";
      } else if (useRange) {
        opts.headers = { Range: "bytes=0-65535" };
      }
      const resp = await fetch(mirror.url, opts);
      if (!isGithub) {
        if (!resp.ok && resp.status !== 206) return null;
        await resp.arrayBuffer();
      }
      const ms = Math.max(1, Math.round(performance.now() - t0));
      return { id: mirror.id, label: mirror.label || mirror.id, ms };
    } catch {
      return null;
    } finally {
      if (timer) clearTimeout(timer);
    }
  }

  function planMirrorProbe(assets, map) {
    // Prefer tiny SHA256SUMS.txt so GitHub (no-cors) can be raced fairly without downloading a large binary.
    const shaAsset = assets.find((a) => /^SHA256SUMS\.txt$/i.test(a.name || ""));
    // iOS's primary link is the App Store, so probe with the mirrored .ipa instead.
    const osAsset = detectedOS === "ios" ? map["ios-ipa"] : map[detectedOS];
    const primaryAsset = shaAsset || osAsset || map.macos || map.windows || assets[0];
    if (!primaryAsset || !Array.isArray(primaryAsset.download_urls) || primaryAsset.download_urls.length < 2) {
      return null;
    }
    const useRange = !shaAsset;
    const mirrors = primaryAsset.download_urls.filter((m) => m && m.id && m.url);
    // Avoid no-cors full download of a huge binary from GitHub if SHA256SUMS.txt is absent.
    let candidates = mirrors.filter((m) => !(useRange && m.id === "github"));
    // A race needs two runners; otherwise every mirror is shown as "not tested".
    if (candidates.length < 2) candidates = [];
    const primaryMatch = mirrors.find((m) => m.url === primaryAsset.browser_download_url);
    const defaultId = (primaryMatch || mirrors[0] || {}).id || null;
    return { mirrors, candidates, useRange, defaultId };
  }

  async function selectFastestMirror(plan, onResult) {
    if (!plan || plan.candidates.length < 2) return null;
    const results = (
      await Promise.all(
        plan.candidates.map(async (m) => {
          const res = await probeMirror(m, plan.useRange);
          if (onResult) onResult(m.id, res);
          return res;
        })
      )
    ).filter(Boolean);
    if (!results.length) return null;
    results.sort((a, b) => a.ms - b.ms);
    return results[0];
  }

  // 5b. Mirror speed-test bar: live probe status, fastest badge, manual switch and re-test.
  const reducedMotion =
    typeof window.matchMedia === "function" && window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  const mirrorUi = {
    phase: "idle", // idle | probing | done | failed
    plan: null,
    map: null,
    results: {}, // id -> { status: pending | ok | fail | skip, ms, shown }
    fastestId: null,
    selectedId: null,
    manual: false,
    run: 0,
  };

  const mirrorLabel = (id) => {
    const m = mirrorUi.plan && mirrorUi.plan.mirrors.find((x) => x.id === id);
    return (m && m.label) || id || "";
  };

  const signalLevel = (ms) => (ms <= 250 ? 3 : ms <= 800 ? 2 : 1);

  function setTextAnimated(el, text) {
    if (el.textContent === text) return;
    el.textContent = text;
    if (!reducedMotion && typeof el.animate === "function") {
      el.animate(
        [
          { opacity: 0, transform: "translateY(4px)" },
          { opacity: 1, transform: "none" },
        ],
        { duration: 260, easing: "cubic-bezier(0.2, 0.8, 0.2, 1)" }
      );
    }
  }

  function positionMirrorThumb() {
    const seg = document.getElementById("mirror-seg");
    if (!seg) return;
    const thumb = seg.querySelector(".mirror-thumb");
    const opt = mirrorUi.selectedId ? seg.querySelector(`.mirror-opt[data-mirror="${mirrorUi.selectedId}"]`) : null;
    const show = Boolean(opt && !opt.hidden && mirrorUi.phase !== "probing");
    if (!show) {
      thumb.classList.remove("is-ready");
      return;
    }
    const firstPlacement = !thumb.classList.contains("is-ready");
    if (firstPlacement) thumb.classList.add("no-anim");
    thumb.style.setProperty("--thumb-x", `${opt.offsetLeft}px`);
    thumb.style.setProperty("--thumb-w", `${opt.offsetWidth}px`);
    if (firstPlacement) {
      void thumb.offsetWidth;
      thumb.classList.remove("no-anim");
    }
    thumb.classList.add("is-ready");
  }

  function renderMirrorBar() {
    const bar = document.getElementById("mirror-bar");
    if (!bar) return;
    const plan = mirrorUi.plan;
    if (!plan || mirrorUi.phase === "idle") {
      bar.hidden = true;
      return;
    }
    bar.hidden = false;
    bar.dataset.state = mirrorUi.phase;
    const probing = mirrorUi.phase === "probing";
    const available = new Set(plan.mirrors.map((m) => m.id));

    bar.querySelectorAll(".mirror-opt").forEach((opt) => {
      const id = opt.getAttribute("data-mirror");
      const r = mirrorUi.results[id] || { status: "skip" };
      const checked = !probing && id === mirrorUi.selectedId;
      opt.hidden = !available.has(id);
      opt.classList.toggle("is-pending", probing && r.status === "pending");
      opt.classList.toggle("is-fail", r.status === "fail");
      opt.classList.toggle("is-fastest", mirrorUi.phase === "done" && id === mirrorUi.fastestId);
      opt.dataset.level = r.status === "ok" ? String(signalLevel(r.ms)) : "0";
      opt.dataset.badge = t("dl.mirror.fastest");
      opt.setAttribute("aria-checked", checked ? "true" : "false");
      opt.tabIndex = checked ? 0 : -1;
      opt.disabled = probing || r.status === "fail";

      const msEl = opt.querySelector(".mirror-ms");
      if (r.status === "ok") msEl.textContent = t("dl.mirror.ms", { ms: r.shown != null ? r.shown : r.ms });
      else if (r.status === "fail") msEl.textContent = t("dl.mirror.unreachable");
      else if (r.status === "skip") msEl.textContent = t("dl.mirror.untested");
      else msEl.textContent = "";
    });

    let status;
    const name = mirrorLabel(mirrorUi.selectedId);
    if (probing) status = t("dl.mirror.testing");
    else if (mirrorUi.phase === "failed") status = t("dl.mirror.failed", { name });
    else if (mirrorUi.manual) status = t("dl.mirror.manual", { name });
    else status = t("dl.mirror.auto", { name, ms: (mirrorUi.results[mirrorUi.fastestId] || {}).ms });
    setTextAnimated(document.getElementById("mirror-status-text"), status);

    const retest = document.getElementById("mirror-retest");
    if (retest) retest.disabled = probing;
    positionMirrorThumb();
  }

  function countUpMirrorMs(id, run) {
    const r = mirrorUi.results[id];
    const opt = document.querySelector(`.mirror-opt[data-mirror="${id}"]`);
    const msEl = opt && opt.querySelector(".mirror-ms");
    if (msEl) {
      msEl.classList.remove("is-fresh");
      void msEl.offsetWidth;
      msEl.classList.add("is-fresh");
    }
    if (reducedMotion || !msEl) {
      r.shown = r.ms;
      return;
    }
    const t0 = performance.now();
    const dur = 420;
    const step = (now) => {
      if (run !== mirrorUi.run || mirrorUi.results[id] !== r) return;
      const p = Math.min(1, (now - t0) / dur);
      r.shown = Math.round(r.ms * (1 - Math.pow(1 - p, 3)));
      msEl.textContent = t("dl.mirror.ms", { ms: r.shown });
      if (p < 1) requestAnimationFrame(step);
    };
    r.shown = 0;
    requestAnimationFrame(step);
  }

  async function runMirrorTest() {
    const plan = mirrorUi.plan;
    if (!plan || mirrorUi.phase === "probing") return;
    const run = ++mirrorUi.run;
    const started = performance.now();
    mirrorUi.phase = "probing";
    mirrorUi.fastestId = null;
    mirrorUi.manual = false;
    mirrorUi.results = {};
    const candidateIds = new Set(plan.candidates.map((m) => m.id));
    plan.mirrors.forEach((m) => {
      mirrorUi.results[m.id] = { status: candidateIds.has(m.id) ? "pending" : "skip" };
    });
    renderMirrorBar();

    const fastest = await selectFastestMirror(plan, (id, res) => {
      if (run !== mirrorUi.run) return;
      mirrorUi.results[id] = res ? { status: "ok", ms: res.ms, shown: 0 } : { status: "fail" };
      renderMirrorBar();
      if (res) countUpMirrorMs(id, run);
    });
    if (run !== mirrorUi.run) return;

    // Hold the probing state briefly so a near-instant result still reads as a deliberate transition.
    const minHold = reducedMotion ? 0 : 650 - (performance.now() - started);
    if (minHold > 0) await new Promise((resolve) => setTimeout(resolve, minHold));
    if (run !== mirrorUi.run) return;

    if (fastest && fastest.id) {
      mirrorUi.phase = "done";
      mirrorUi.fastestId = fastest.id;
      mirrorUi.selectedId = fastest.id;
    } else {
      mirrorUi.phase = "failed";
      const usable = (id) => id && (mirrorUi.results[id] || {}).status !== "fail";
      mirrorUi.selectedId = usable(plan.defaultId)
        ? plan.defaultId
        : (plan.mirrors.find((m) => usable(m.id)) || { id: plan.defaultId }).id;
    }
    applyDownloadLinks(mirrorUi.map, mirrorUi.selectedId);
    renderMirrorBar();
  }

  function selectMirror(id) {
    const r = mirrorUi.results[id];
    if (mirrorUi.phase === "probing" || !r || r.status === "fail") return;
    mirrorUi.selectedId = id;
    mirrorUi.manual = mirrorUi.phase === "done" ? id !== mirrorUi.fastestId : id !== mirrorUi.plan.defaultId;
    applyDownloadLinks(mirrorUi.map, id);
    renderMirrorBar();
  }

  function startMirrorTest(assets, map) {
    mirrorUi.plan = planMirrorProbe(assets, map);
    mirrorUi.map = map;
    if (!mirrorUi.plan || mirrorUi.plan.mirrors.length < 2) {
      mirrorUi.phase = "idle";
      renderMirrorBar();
      return Promise.resolve();
    }
    mirrorUi.phase = "idle";
    mirrorUi.selectedId = mirrorUi.plan.defaultId;
    return runMirrorTest();
  }

  function bindMirrorBar() {
    const seg = document.getElementById("mirror-seg");
    const retest = document.getElementById("mirror-retest");
    if (!seg) return;
    seg.addEventListener("click", (e) => {
      const opt = e.target.closest(".mirror-opt");
      if (opt && !opt.disabled) selectMirror(opt.getAttribute("data-mirror"));
    });
    // Radio-group keyboard model: arrows move between selectable mirrors.
    seg.addEventListener("keydown", (e) => {
      const dir = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[e.key];
      if (!dir) return;
      const opts = Array.from(seg.querySelectorAll(".mirror-opt")).filter((o) => !o.hidden && !o.disabled);
      if (!opts.length) return;
      e.preventDefault();
      const idx = opts.indexOf(document.activeElement);
      const next = opts[(idx + dir + opts.length) % opts.length];
      selectMirror(next.getAttribute("data-mirror"));
      next.focus();
    });
    if (retest) retest.addEventListener("click", () => runMirrorTest());

    let resizeRaf = 0;
    window.addEventListener("resize", () => {
      cancelAnimationFrame(resizeRaf);
      resizeRaf = requestAnimationFrame(positionMirrorThumb);
    });
  }

  async function syncDownloads() {
    const rel =
      (await fetchJson("/v1/latest-release")) ||
      (await fetchJson("https://api.github.com/repos/onekb/OpenUU/releases/latest", {
        headers: { Accept: "application/vnd.github+json" },
      }));
    if (!rel) return;

    if (rel.tag_name) {
      latestVer = rel.tag_name;
      document.querySelectorAll("[data-ver]").forEach((el) => {
        el.textContent = rel.tag_name;
      });
    }
    const assets = Array.isArray(rel.assets) ? rel.assets : [];
    const map = {
      macos:
        assets.find((a) => /macos.*arm64\.dmg$/i.test(a.name)) ||
        assets.find((a) => /\.dmg$/i.test(a.name)),
      "macos-intel": assets.find((a) => /macos.*(x86_64|intel|x64)\.dmg$/i.test(a.name)),
      windows:
        assets.find((a) => /windows.*setup\.exe$/i.test(a.name)) ||
        assets.find((a) => /windows.*\.(exe|msi)$/i.test(a.name)) ||
        assets.find((a) => /windows.*\.zip$/i.test(a.name)),
      "windows-zip": assets.find((a) => /windows.*\.zip$/i.test(a.name)),
      linux:
        assets.find((a) => /linux.*(amd64|x86_64).*\.deb$/i.test(a.name)) ||
        assets.find((a) => /linux.*\.deb$/i.test(a.name)),
      "linux-arm64": assets.find((a) => /linux.*(arm64|aarch64).*\.deb$/i.test(a.name)),
      "linux-tar": assets.find((a) => /linux.*(x86_64|amd64).*\.tar\.gz$/i.test(a.name)),
      "linux-arm64-tar": assets.find((a) => /linux.*(arm64|aarch64).*\.tar\.gz$/i.test(a.name)),
      android: assets.find((a) => /\.apk$/i.test(a.name)),
      // `ios` is the App Store listing; only the sideload .ipa follows the mirrors.
      "ios-ipa": assets.find((a) => /\.ipa$/i.test(a.name)),
      "web-zip": assets.find((a) => /web-client.*\.zip$/i.test(a.name)),
    };
    // Only offer the binary for this release and CPU, never a notices file or an older plugin.
    for (const [key, suffix] of [
      ["tailscale-arm64", "Tailscale-arm64"],
      ["tailscale-x86_64", "Tailscale-x86_64"],
      ["tailscale-win-x64", "Tailscale-win-x64.exe"],
    ]) {
      const asset = assets.find((a) => a.name === "OpenUU-" + rel.tag_name + "-" + suffix);
      map[key] = asset;
      const link = document.querySelector(`a[data-dl-link="${key}"]`);
      if (link) link.hidden = !pickMirrorUrl(asset);
    }
    applyDownloadLinks(map, null);

    if (map.windows) {
      winFallbackVer = null;
    } else {
      const winLink = document.querySelector('a[data-dl-link="windows"]');
      winFallbackVer = winLink ? versionFromUrl(winLink.href) : null;
    }
    renderWinFallback();

    // Race R2 / CF CDN / GitHub mirrors in background and switch all download links to the fastest one.
    await startMirrorTest(assets, map);
  }

  function syncRelease() {
    return Promise.allSettled([syncDownloads(), syncStars()]);
  }

  // 6. Gentle scroll reveal. Content stays visible unless JS opts in here, and
  //    reduced-motion visitors never get the hidden starting state.
  function initReveal() {
    const els = document.querySelectorAll("[data-reveal]");
    if (!els.length || reducedMotionMq.matches || typeof IntersectionObserver === "undefined") return;
    document.documentElement.classList.add("js-reveal");
    const io = new IntersectionObserver(
      (entries) => {
        entries.forEach((e) => {
          if (!e.isIntersecting) return;
          e.target.classList.add("is-in");
          io.unobserve(e.target);
        });
      },
      { rootMargin: "0px 0px -8% 0px", threshold: 0.06 }
    );
    els.forEach((el) => io.observe(el));
    // Anchor jumps (e.g. #openuu-nano) must never land on a still-hidden block.
    window.addEventListener("hashchange", () => els.forEach((el) => el.classList.add("is-in")));
  }

  // 7. Copy helper (language-aware)
  function bindCopy(id, getText, normalKey) {
    const btn = document.getElementById(id);
    if (!btn) return;
    let resetTimer = null;
    btn.addEventListener("click", async () => {
      const txt = getText();
      try {
        await navigator.clipboard.writeText(txt);
      } catch {
        const ta = document.createElement("textarea");
        ta.value = txt;
        ta.style.position = "fixed";
        ta.style.opacity = "0";
        document.body.appendChild(ta);
        ta.select();
        document.execCommand("copy");
        document.body.removeChild(ta);
      }
      btn.textContent = t("faq.copied");
      if (resetTimer) clearTimeout(resetTimer);
      resetTimer = setTimeout(() => {
        btn.textContent = t(normalKey);
        resetTimer = null;
      }, 2000);
    });
  }

  document.addEventListener("DOMContentLoaded", () => {
    if (window.OpenUUI18n) window.OpenUUI18n.init();

    const promptEl = document.getElementById("ai-prompt-box");
    const syncPrompt = () => {
      if (promptEl) promptEl.textContent = getSelfHostPrompt();
    };
    syncPrompt();

    initDesktopStage();
    initReveal();
    detectOS();
    initWinFallback();
    renderHealthStatus();
    checkHealth();
    bindMirrorBar();
    syncRelease();

    bindCopy("copy-prompt", () => getSelfHostPrompt(), "faq.copy_prompt");

    window.addEventListener("openuu:langchange", () => {
      syncPrompt();
      renderOSButtons();
      renderHealthStatus();
      renderWinFallback();
      renderMirrorBar();
    });
  });
})();
