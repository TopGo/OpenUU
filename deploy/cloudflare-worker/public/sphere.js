/* OpenUU hero feature sphere: 19 signature features on a rotating Fibonacci sphere. */
(() => {
  const t = (key) => (window.OpenUUI18n ? window.OpenUUI18n.t(key) : key);

  const GROUPS = {
    window: "#10b981",
    mobile: "#0ea5e9",
    net: "#14b8a6"
  };
  const IDLE_TINTS = [GROUPS.net, GROUPS.window, GROUPS.mobile];

  // n: i18n index (sphere.fN.t / sphere.fN.d), rel: semantically related features
  const FEATURES = [
    { n: 1, g: "window", star: true, href: "#why", rel: [2, 3, 13] },
    { n: 2, g: "window", star: true, href: "#why", rel: [1, 3, 5] },
    { n: 3, g: "window", star: true, href: "#why", rel: [1, 8, 15] },
    { n: 4, g: "window", star: false, href: "#why", rel: [1, 3, 13] },
    { n: 5, g: "window", star: true, href: "#why", rel: [1, 2, 17] },
    { n: 6, g: "window", star: false, href: "#why", rel: [11, 7, 1] },
    { n: 7, g: "window", star: true, href: "#download", rel: [1, 3, 20] },
    { n: 8, g: "mobile", star: true, href: "#mobile", rel: [3, 12, 9] },
    { n: 9, g: "mobile", star: true, href: "#mobile", rel: [10, 11, 8] },
    { n: 10, g: "mobile", star: false, href: "#mobile", rel: [9, 11, 13] },
    { n: 11, g: "mobile", star: false, href: "#mobile", rel: [6, 10, 9] },
    { n: 12, g: "mobile", star: true, href: "#mobile", rel: [8, 15, 19] },
    { n: 13, g: "mobile", star: true, href: "#web-client", rel: [1, 4, 20] },
    { n: 15, g: "net", star: true, href: "#why", rel: [16, 17, 20] },
    { n: 16, g: "net", star: true, href: "#why", rel: [15, 20, 17] },
    { n: 17, g: "net", star: false, href: "#download", rel: [15, 5, 20] },
    { n: 18, g: "net", star: false, href: "#why", rel: [19, 15, 1] },
    { n: 19, g: "net", star: false, href: "#why", rel: [18, 20, 12] },
    { n: 20, g: "net", star: false, href: "#faq", rel: [16, 19, 15] }
  ];

  const AUTO_SPEED = 0.16; // rad/s
  const BASE_PITCH = -0.32;
  const BRAKE_K = 18; // fast, smooth stop when a keyword is hovered
  const RESUME_K = 1.7; // gentle ramp back / inertia decay
  const LEAVE_DELAY = 120;
  const LEAVE_DELAY_DOCKED = 650; // docked card sits below the sphere, give the pointer time to reach it
  const SWITCH_DELAY = 90;
  const SVG_NS = "http://www.w3.org/2000/svg";

  function init() {
    const root = document.getElementById("feature-sphere");
    if (!root) return;
    const stage = root.querySelector(".sphere-stage");
    const nodesWrap = root.querySelector(".sphere-nodes");
    const svg = root.querySelector(".sphere-links");
    const cardWrap = root.querySelector(".sphere-card-wrap");
    const card = root.querySelector(".sphere-card");
    if (!stage || !nodesWrap || !svg || !card || !cardWrap) return;

    const cardTag = card.querySelector(".sphere-tag-txt");
    const cardStar = card.querySelector(".sphere-card-star");
    const cardTitle = card.querySelector(".sphere-card-title");
    const cardDesc = card.querySelector(".sphere-card-desc");
    const cardMore = card.querySelector(".sphere-card-more");
    const cardClose = card.querySelector(".sphere-card-close");
    const hint = root.querySelector(".sphere-hint-txt");

    const mqReduce = window.matchMedia("(prefers-reduced-motion: reduce)");
    const mqDock = window.matchMedia("(max-width: 1023px)");
    const mqHover = window.matchMedia("(hover: hover) and (pointer: fine)");
    let reduced = mqReduce.matches;
    let docked = mqDock.matches;

    /* ---------------------------------------------------------------- geometry */
    const N = FEATURES.length;
    const golden = Math.PI * (3 - Math.sqrt(5));
    // Interleave groups across the sphere instead of stacking them in latitude bands
    const nodes = FEATURES.map((f, i) => {
      const slot = (i * 7) % N;
      const y = 1 - ((slot + 0.5) / N) * 2;
      const r = Math.sqrt(1 - y * y);
      const th = golden * slot;
      return {
        f,
        id: f.n,
        p: [Math.cos(th) * r, y, Math.sin(th) * r],
        x: 0,
        y: 0,
        z: 0,
        emph: 0,
        el: null,
        pill: null,
        label: null
      };
    });
    const byId = new Map(nodes.map((n) => [n.id, n]));

    // Ambient constellation: each node to its 2 nearest neighbours (deduped)
    const edges = [];
    const edgeKeys = new Set();
    nodes.forEach((a, i) => {
      const near = nodes
        .map((b, j) => ({ j, d: j === i ? Infinity : dist3(a.p, b.p) }))
        .sort((u, v) => u.d - v.d)
        .slice(0, 2);
      near.forEach(({ j }) => {
        const key = i < j ? `${i}-${j}` : `${j}-${i}`;
        if (!edgeKeys.has(key)) {
          edgeKeys.add(key);
          edges.push([i, j]);
        }
      });
    });

    function dist3(a, b) {
      const dx = a[0] - b[0];
      const dy = a[1] - b[1];
      const dz = a[2] - b[2];
      return dx * dx + dy * dy + dz * dz;
    }

    /* ---------------------------------------------------------------- DOM build */
    nodes.forEach((n) => {
      const el = document.createElement("div");
      el.className = "sphere-node";
      el.dataset.group = n.f.g;
      el.style.setProperty("--c", GROUPS[n.f.g]);
      const pill = document.createElement("button");
      pill.type = "button";
      pill.className = "sphere-pill";
      pill.dataset.id = String(n.id);
      pill.setAttribute("aria-describedby", "sphere-card-desc");
      if (n.f.star) {
        el.classList.add("is-star");
        const dot = document.createElement("i");
        dot.className = "sphere-star-dot";
        dot.setAttribute("aria-hidden", "true");
        pill.appendChild(dot);
      } else {
        const dot = document.createElement("i");
        dot.className = "sphere-dot";
        dot.setAttribute("aria-hidden", "true");
        pill.appendChild(dot);
      }
      const label = document.createElement("span");
      label.className = "sphere-pill-txt";
      pill.appendChild(label);
      el.appendChild(pill);
      nodesWrap.appendChild(el);
      n.el = el;
      n.pill = pill;
      n.label = label;
    });

    // SVG layers: guide rings, ambient edges, highlighted arcs + pulses
    svg.innerHTML = "";
    const defs = el("defs");
    svg.appendChild(defs);
    const glowFilter = el("filter", { id: "sphere-glow", x: "-50%", y: "-50%", width: "200%", height: "200%" });
    const blur = el("feGaussianBlur", { stdDeviation: "2.4", result: "b" });
    const merge = el("feMerge");
    merge.appendChild(el("feMergeNode", { in: "b" }));
    merge.appendChild(el("feMergeNode", { in: "SourceGraphic" }));
    glowFilter.appendChild(blur);
    glowFilter.appendChild(merge);
    defs.appendChild(glowFilter);

    const outline = el("circle", { class: "sphere-outline" });
    svg.appendChild(outline);
    const guideG = el("g", { class: "sphere-guides" });
    svg.appendChild(guideG);
    // latitude rings (y) and meridians (angle around Y)
    const guides = [
      { lat: 0 },
      { lat: 0.5 },
      { lat: -0.5 },
      { mer: 0 },
      { mer: Math.PI / 2 }
    ].map((g) => {
      const path = el("path");
      guideG.appendChild(path);
      return { ...g, path };
    });
    const edgeG = el("g", { class: "sphere-edges" });
    svg.appendChild(edgeG);
    const edgePaths = edges.map(() => {
      const path = el("path");
      edgeG.appendChild(path);
      return path;
    });

    const linkG = el("g", { class: "sphere-arcs" });
    svg.appendChild(linkG);
    const links = [0, 1, 2].map((i) => {
      const grad = el("linearGradient", { id: `sphere-arc-g${i}`, gradientUnits: "userSpaceOnUse" });
      const s0 = el("stop", { offset: "0%" });
      const s1 = el("stop", { offset: "100%" });
      grad.appendChild(s0);
      grad.appendChild(s1);
      defs.appendChild(grad);
      const halo = el("path", { class: "sphere-arc-halo", stroke: `url(#sphere-arc-g${i})` });
      const line = el("path", { class: "sphere-arc", stroke: `url(#sphere-arc-g${i})`, pathLength: "100" });
      const pulseHalo = el("circle", { class: "sphere-pulse-halo", r: "6" });
      const pulse = el("circle", { class: "sphere-pulse", r: "2.6", filter: "url(#sphere-glow)" });
      linkG.appendChild(halo);
      linkG.appendChild(line);
      linkG.appendChild(pulseHalo);
      linkG.appendChild(pulse);
      return { grad, s0, s1, halo, line, pulse, pulseHalo, target: null, alpha: 0 };
    });

    function el(tag, attrs) {
      const node = document.createElementNS(SVG_NS, tag);
      if (attrs) Object.entries(attrs).forEach(([k, v]) => node.setAttribute(k, v));
      return node;
    }

    /* ---------------------------------------------------------------- state */
    let size = 460;
    let stageOffX = 0;
    let stageOffY = 0;
    let cardW = 280;
    let cardH = 170;
    let R = 166;
    let yaw = 0.6;
    let pitch = BASE_PITCH;
    let speed = reduced ? 0 : AUTO_SPEED;
    let dir = 1;
    let lastTs = 0;
    let rafId = 0;
    let inView = true;
    let pageVisible = !document.hidden;

    let activeId = null; // node whose card is currently shown
    let lastActiveId = null; // kept for fade-out of arcs
    let hoverId = null;
    let focusId = null;
    let lockedId = null;
    let overCard = false;
    let focusInCard = false;
    let releaseTimer = 0;
    let switchTimer = 0;
    let tintTimer = 0;
    let tintIdx = 0;

    const drag = {
      id: null,
      active: false,
      startX: 0,
      startY: 0,
      lastX: 0,
      lastY: 0,
      lastT: 0,
      vx: 0,
      pointerType: "mouse"
    };
    let suppressClick = false;

    /* ---------------------------------------------------------------- i18n */
    function applyText() {
      nodes.forEach((n) => {
        const txt = t(`sphere.f${n.id}.t`);
        n.label.textContent = txt;
        // long labels (de / fr / ru / es …) shrink first, then wrap onto two lines
        n.pill.classList.toggle("is-long", txt.length > 15);
        n.pill.classList.toggle("is-xlong", txt.length > 21);
        n.pill.setAttribute("aria-label", `${txt}${n.f.star ? ` · ${t("sphere.star")}` : ""}`);
      });
      stage.setAttribute("aria-label", t("sphere.aria"));
      if (hint) hint.textContent = mqHover.matches ? t("sphere.hint") : t("sphere.hint_touch");
      if (cardClose) cardClose.setAttribute("aria-label", t("sphere.close"));
      root.querySelectorAll("[data-sphere-group]").forEach((g) => {
        g.textContent = t(`sphere.g.${g.getAttribute("data-sphere-group")}`);
      });
      if (activeId != null) fillCard(byId.get(activeId));
    }

    function fillCard(n) {
      if (!n) return;
      card.style.setProperty("--c", GROUPS[n.f.g]);
      card.dataset.group = n.f.g;
      cardTag.textContent = t(`sphere.g.${n.f.g}`);
      cardStar.hidden = !n.f.star;
      cardStar.textContent = `★ ${t("sphere.star")}`;
      cardTitle.textContent = t(`sphere.f${n.id}.t`);
      cardDesc.textContent = t(`sphere.f${n.id}.d`);
      cardMore.textContent = t("sphere.more");
      cardMore.setAttribute("href", n.f.href);
    }

    /* ---------------------------------------------------------------- activation */
    function desiredId() {
      if (drag.active) return lockedId;
      return hoverId ?? lockedId ?? focusId ?? (overCard || focusInCard ? activeId : null);
    }

    function sync() {
      const want = desiredId();
      if (want === activeId) {
        clearTimeout(releaseTimer);
        clearTimeout(switchTimer);
        return;
      }
      if (want == null) {
        clearTimeout(switchTimer);
        clearTimeout(releaseTimer);
        releaseTimer = setTimeout(() => {
          if (desiredId() == null) setActive(null);
        }, docked ? LEAVE_DELAY_DOCKED : LEAVE_DELAY);
        return;
      }
      clearTimeout(releaseTimer);
      // Hover-intent: when a card is already open, passing over another keyword on the
      // way to the card shouldn't hijack it.
      if (activeId != null && want === hoverId && want !== lockedId && !drag.active) {
        clearTimeout(switchTimer);
        switchTimer = setTimeout(() => {
          const w = desiredId();
          if (w != null && w !== activeId) setActive(w);
        }, SWITCH_DELAY);
        return;
      }
      setActive(want);
    }

    function setActive(id) {
      clearTimeout(switchTimer);
      clearTimeout(releaseTimer);
      if (id === activeId) return;
      const prev = activeId != null ? byId.get(activeId) : null;
      if (prev) prev.el.classList.remove("is-active");
      nodes.forEach((n) => n.el.classList.remove("is-related"));
      activeId = id;
      const n = id != null ? byId.get(id) : null;
      if (n) {
        lastActiveId = id;
        n.el.classList.add("is-active");
        n.f.rel.forEach((r) => byId.get(r).el.classList.add("is-related"));
        links.forEach((l, i) => {
          l.target = n.f.rel[i] ?? null;
        });
        fillCard(n);
        card.classList.remove("is-swap");
        void card.offsetWidth;
        card.classList.add("is-swap");
        cardW = card.offsetWidth || 280;
        cardH = card.offsetHeight || 170;
        root.classList.add("has-active");
        cardWrap.classList.add("is-open");
        card.setAttribute("aria-hidden", "false");
        setTint(GROUPS[n.f.g]);
        stopTintCycle();
      } else {
        root.classList.remove("has-active");
        cardWrap.classList.remove("is-open");
        card.setAttribute("aria-hidden", "true");
        startTintCycle();
      }
      wake();
    }

    function setLocked(id) {
      lockedId = id;
      nodes.forEach((m) => {
        const on = m.id === lockedId;
        m.el.classList.toggle("is-locked", on);
        m.pill.setAttribute("aria-pressed", on ? "true" : "false");
      });
      root.classList.toggle("is-locked", lockedId != null);
    }

    function closeAll() {
      setLocked(null);
      hoverId = null;
      focusId = null;
      overCard = false;
      focusInCard = false;
      setActive(null);
    }

    function setTint(color) {
      root.style.setProperty("--sphere-tint", color);
    }

    function startTintCycle() {
      stopTintCycle();
      if (reduced) {
        setTint(GROUPS.net);
        return;
      }
      setTint(IDLE_TINTS[tintIdx % IDLE_TINTS.length]);
      tintTimer = setInterval(() => {
        if (activeId != null || root.dataset.focusGroup) return;
        tintIdx += 1;
        setTint(IDLE_TINTS[tintIdx % IDLE_TINTS.length]);
      }, 4200);
    }

    function stopTintCycle() {
      clearInterval(tintTimer);
      tintTimer = 0;
    }

    /* ---------------------------------------------------------------- events */
    nodes.forEach((n) => {
      n.pill.addEventListener("pointerenter", (e) => {
        if (e.pointerType === "touch" || drag.active) return;
        hoverId = n.id;
        sync();
      });
      n.pill.addEventListener("pointerleave", (e) => {
        if (e.pointerType === "touch") return;
        if (hoverId === n.id) hoverId = null;
        sync();
      });
      n.pill.addEventListener("focus", () => {
        let kbd = true;
        try {
          kbd = n.pill.matches(":focus-visible");
        } catch {}
        if (!kbd) return;
        focusId = n.id;
        sync();
      });
      n.pill.addEventListener("blur", () => {
        if (focusId === n.id) focusId = null;
        sync();
      });
      n.pill.addEventListener("click", () => {
        if (suppressClick) return;
        if (lockedId === n.id) {
          setLocked(null);
          if (docked || !mqHover.matches) {
            hoverId = null;
            focusId = null;
          }
        } else {
          setLocked(n.id);
          if (hoverId != null && hoverId !== n.id) hoverId = n.id;
        }
        sync();
        if (lockedId == null && desiredId() == null) setActive(null);
      });
    });

    card.addEventListener("pointerenter", (e) => {
      if (e.pointerType === "touch") return;
      overCard = true;
      sync();
    });
    card.addEventListener("pointerleave", (e) => {
      if (e.pointerType === "touch") return;
      overCard = false;
      sync();
    });
    card.addEventListener("focusin", () => {
      focusInCard = true;
      sync();
    });
    card.addEventListener("focusout", (e) => {
      if (card.contains(e.relatedTarget)) return;
      focusInCard = false;
      sync();
    });
    cardMore.addEventListener("click", () => {
      closeAll();
    });
    if (cardClose) {
      cardClose.addEventListener("click", () => {
        const back = lockedId != null ? byId.get(lockedId) : null;
        closeAll();
        if (back && card.contains(document.activeElement)) back.pill.focus({ preventScroll: true });
      });
    }

    document.addEventListener("keydown", (e) => {
      if (e.key !== "Escape" || activeId == null) return;
      const n = byId.get(activeId);
      const inCard = card.contains(document.activeElement);
      closeAll();
      if (inCard && n) n.pill.focus({ preventScroll: true });
    });

    document.addEventListener("pointerdown", (e) => {
      if (lockedId == null) return;
      if (stage.contains(e.target) || card.contains(e.target)) return;
      closeAll();
    });

    // Legend chips: hovering a group tints the core and dims the other groups
    root.querySelectorAll(".sphere-legend [data-group]").forEach((chip) => {
      chip.addEventListener("pointerenter", () => {
        if (activeId != null) return;
        root.dataset.focusGroup = chip.dataset.group;
        setTint(GROUPS[chip.dataset.group]);
      });
      chip.addEventListener("pointerleave", () => {
        delete root.dataset.focusGroup;
        if (activeId == null) setTint(IDLE_TINTS[tintIdx % IDLE_TINTS.length]);
      });
    });

    /* ---------------------------------------------------------------- drag */
    stage.addEventListener("pointerdown", (e) => {
      if (e.button !== 0 && e.pointerType === "mouse") return;
      drag.id = e.pointerId;
      drag.active = false;
      drag.startX = drag.lastX = e.clientX;
      drag.startY = drag.lastY = e.clientY;
      drag.lastT = performance.now();
      drag.vx = 0;
      drag.pointerType = e.pointerType;
    });

    stage.addEventListener("pointermove", (e) => {
      if (drag.id !== e.pointerId) return;
      const dx = e.clientX - drag.startX;
      const dy = e.clientY - drag.startY;
      if (!drag.active) {
        if (Math.abs(dx) < 6 || Math.abs(dx) < Math.abs(dy)) {
          if (Math.abs(dy) > 10) drag.id = null; // vertical intent: let the page scroll
          return;
        }
        drag.active = true;
        root.classList.add("is-dragging");
        try {
          stage.setPointerCapture(e.pointerId);
        } catch {}
        setLocked(null);
        hoverId = null;
        focusId = null;
        overCard = false;
        setActive(null);
      }
      const now = performance.now();
      const mx = e.clientX - drag.lastX;
      const my = e.clientY - drag.lastY;
      const dt = Math.max(1, now - drag.lastT) / 1000;
      const k = 1 / Math.max(80, R * 1.15);
      yaw += mx * k;
      if (drag.pointerType !== "touch") {
        pitch = Math.max(-0.95, Math.min(0.45, pitch - my * k));
      }
      // low-pass the instantaneous angular velocity for a natural fling
      drag.vx = drag.vx * 0.6 + ((mx * k) / dt) * 0.4;
      drag.lastX = e.clientX;
      drag.lastY = e.clientY;
      drag.lastT = now;
      speed = 0;
      wake();
    });

    function endDrag(e) {
      if (drag.id !== e.pointerId) return;
      if (drag.active) {
        const idle = performance.now() - drag.lastT;
        const v = idle > 90 ? 0 : drag.vx;
        speed = reduced ? 0 : Math.max(-6, Math.min(6, v));
        if (Math.abs(v) > 0.05) dir = v > 0 ? 1 : -1;
        suppressClick = true;
        setTimeout(() => {
          suppressClick = false;
        }, 0);
        root.classList.remove("is-dragging");
        wake();
      }
      drag.active = false;
      drag.id = null;
    }
    stage.addEventListener("pointerup", endDrag);
    stage.addEventListener("pointercancel", (e) => {
      if (drag.id !== e.pointerId) return;
      root.classList.remove("is-dragging");
      drag.active = false;
      drag.id = null;
    });
    stage.addEventListener(
      "click",
      (e) => {
        if (suppressClick) {
          e.stopPropagation();
          e.preventDefault();
        }
      },
      true
    );
    stage.addEventListener("dragstart", (e) => e.preventDefault());

    /* ---------------------------------------------------------------- render */
    function project(p) {
      const cy = Math.cos(yaw);
      const sy = Math.sin(yaw);
      const cp = Math.cos(pitch);
      const sp = Math.sin(pitch);
      // rotate around Y (yaw), then around X (pitch)
      const x1 = p[0] * cy + p[2] * sy;
      const z1 = -p[0] * sy + p[2] * cy;
      const y2 = p[1] * cp - z1 * sp;
      const z2 = p[1] * sp + z1 * cp;
      const persp = 1 + z2 * 0.16;
      return [x1 * R * persp, -y2 * R * persp, z2];
    }

    function arcPath(ax, ay, bx, by, lift) {
      // quadratic Bézier bowed away from the centre so it reads as a great-circle arc
      const mx = (ax + bx) / 2;
      const my = (ay + by) / 2;
      const len = Math.hypot(mx, my) || 1;
      const chord = Math.hypot(bx - ax, by - ay);
      const push = Math.min(R * 0.55, chord * lift);
      const cx = mx + (mx / len) * push;
      const cy = my + (my / len) * push;
      return { d: `M${ax.toFixed(1)} ${ay.toFixed(1)}Q${cx.toFixed(1)} ${cy.toFixed(1)} ${bx.toFixed(1)} ${by.toFixed(1)}`, cx, cy };
    }

    function render(dt, now) {
      const half = size / 2;
      nodes.forEach((n) => {
        const [x, y, z] = project(n.p);
        n.x = x;
        n.y = y;
        n.z = z;
        const depth = (z + 1) / 2; // 0 = back, 1 = front
        const target = n.id === activeId ? 1 : 0;
        n.emph += (target - n.emph) * (1 - Math.exp(-dt * 14));
        const base = 0.72 + 0.32 * depth;
        const s = base + n.emph * Math.max(0, 1.06 - base);
        const o = Math.min(1, 0.26 + 0.74 * Math.pow(depth, 1.25) + n.emph);
        n.el.style.transform = `translate3d(${(half + x).toFixed(2)}px, ${(half + y).toFixed(2)}px, 0) scale(${s.toFixed(3)})`;
        n.el.style.opacity = o.toFixed(3);
        n.el.style.zIndex = String(n.id === activeId ? 960 : Math.round(500 + z * 400));
        n.el.classList.toggle("is-back", z < -0.2);
      });

      // guide rings
      guides.forEach((g) => {
        let d = "";
        for (let i = 0; i <= 48; i += 1) {
          const a = (i / 48) * Math.PI * 2;
          let p;
          if (g.lat !== undefined) {
            const r = Math.sqrt(1 - g.lat * g.lat);
            p = [Math.cos(a) * r, g.lat, Math.sin(a) * r];
          } else {
            p = [Math.cos(a) * Math.cos(g.mer), Math.sin(a), Math.cos(a) * Math.sin(g.mer)];
          }
          const [x, y] = project(p);
          d += `${i ? "L" : "M"}${(half + x).toFixed(1)} ${(half + y).toFixed(1)}`;
        }
        g.path.setAttribute("d", d);
      });

      // ambient constellation edges
      const dimEdges = activeId != null ? 0.45 : 1;
      edges.forEach(([i, j], k) => {
        const a = nodes[i];
        const b = nodes[j];
        const { d } = arcPath(a.x, a.y, b.x, b.y, 0.18);
        const depth = ((a.z + b.z) / 2 + 1) / 2;
        const path = edgePaths[k];
        path.setAttribute("d", d);
        path.style.strokeOpacity = ((0.035 + 0.2 * depth * depth) * dimEdges).toFixed(3);
      });

      // highlighted arcs + flowing pulses
      const src = byId.get(activeId ?? lastActiveId);
      links.forEach((l, i) => {
        const want = activeId != null && l.target != null ? 1 : 0;
        l.alpha += (want - l.alpha) * (1 - Math.exp(-dt * (want ? 9 : 12)));
        if (!src || l.target == null || l.alpha < 0.01) {
          l.line.style.opacity = "0";
          l.halo.style.opacity = "0";
          l.pulse.style.opacity = "0";
          l.pulseHalo.style.opacity = "0";
          return;
        }
        const tgt = byId.get(l.target);
        const ax = half + src.x;
        const ay = half + src.y;
        const bx = half + tgt.x;
        const by = half + tgt.y;
        const arc = arcPath(ax - half, ay - half, bx - half, by - half, 0.32);
        const cx = arc.cx + half;
        const cy = arc.cy + half;
        const d = `M${ax.toFixed(1)} ${ay.toFixed(1)}Q${cx.toFixed(1)} ${cy.toFixed(1)} ${bx.toFixed(1)} ${by.toFixed(1)}`;
        l.line.setAttribute("d", d);
        l.halo.setAttribute("d", d);
        l.grad.setAttribute("x1", ax.toFixed(1));
        l.grad.setAttribute("y1", ay.toFixed(1));
        l.grad.setAttribute("x2", bx.toFixed(1));
        l.grad.setAttribute("y2", by.toFixed(1));
        l.s0.setAttribute("stop-color", GROUPS[src.f.g]);
        l.s1.setAttribute("stop-color", GROUPS[tgt.f.g]);
        const depth = (tgt.z + 1) / 2;
        const a = l.alpha * (0.45 + 0.55 * depth);
        l.line.style.opacity = a.toFixed(3);
        l.halo.style.opacity = (a * 0.5).toFixed(3);
        // draw-in: reveal the arc from the hovered node outward
        l.line.style.strokeDashoffset = String((1 - l.alpha) * 100);
        if (reduced) {
          l.pulse.style.opacity = "0";
          l.pulseHalo.style.opacity = "0";
          return;
        }
        const u = ((now / 1500 + i * 0.33) % 1 + 1) % 1;
        const iu = 1 - u;
        const px = iu * iu * ax + 2 * iu * u * cx + u * u * bx;
        const py = iu * iu * ay + 2 * iu * u * cy + u * u * by;
        const fade = Math.sin(u * Math.PI);
        l.pulse.setAttribute("cx", px.toFixed(1));
        l.pulse.setAttribute("cy", py.toFixed(1));
        l.pulseHalo.setAttribute("cx", px.toFixed(1));
        l.pulseHalo.setAttribute("cy", py.toFixed(1));
        const pc = GROUPS[u < 0.5 ? src.f.g : tgt.f.g];
        l.pulse.setAttribute("fill", pc);
        l.pulseHalo.setAttribute("fill", pc);
        l.pulse.style.opacity = (l.alpha * fade).toFixed(3);
        l.pulseHalo.style.opacity = (l.alpha * fade * 0.28).toFixed(3);
      });

      if (activeId != null && !docked) placeCard();
    }

    function placeCard() {
      const n = byId.get(activeId);
      if (!n) return;
      const offX = stageOffX;
      const offY = stageOffY;
      const half = size / 2;
      const nx = offX + half + n.x;
      const ny = offY + half + n.y;
      const cw = cardW;
      const ch = cardH;
      const pillH = 30;
      const below = n.y < 0;
      let left = nx - cw / 2;
      left = Math.max(offX - 8, Math.min(offX + size - cw + 8, left));
      let top = below ? ny + pillH : ny - pillH - ch;
      top = Math.max(offY - 24, Math.min(offY + size - ch + 24, top));
      card.style.left = `${left.toFixed(1)}px`;
      card.style.top = `${top.toFixed(1)}px`;
      card.dataset.side = below ? "below" : "above";
      card.style.setProperty("--arrow-x", `${Math.max(18, Math.min(cw - 18, nx - left)).toFixed(1)}px`);
    }

    function frame(ts) {
      rafId = 0;
      const dt = lastTs ? Math.min(0.05, (ts - lastTs) / 1000) : 0.016;
      lastTs = ts;

      if (!drag.active) {
        const hold = activeId != null || lockedId != null || hoverId != null;
        const target = hold || reduced ? 0 : AUTO_SPEED * dir;
        const k = target === 0 && hold ? BRAKE_K : RESUME_K;
        speed += (target - speed) * (1 - Math.exp(-dt * k));
        if (Math.abs(speed) < 1e-4 && target === 0) speed = 0;
        yaw += speed * dt;
        // relax the tilt back to the resting angle
        pitch += (BASE_PITCH - pitch) * (1 - Math.exp(-dt * 0.9));
      }

      render(dt, ts);

      const settled =
        reduced &&
        !drag.active &&
        speed === 0 &&
        Math.abs(pitch - BASE_PITCH) < 1e-3 &&
        nodes.every((n) => Math.abs(n.emph - (n.id === activeId ? 1 : 0)) < 0.01) &&
        links.every((l) => Math.abs(l.alpha - (activeId != null && l.target != null ? 1 : 0)) < 0.01);
      if (settled) {
        lastTs = 0;
        return;
      }
      schedule();
    }

    function schedule() {
      if (rafId || !inView || !pageVisible) return;
      rafId = requestAnimationFrame(frame);
    }

    function wake() {
      schedule();
    }

    function sleep() {
      if (rafId) cancelAnimationFrame(rafId);
      rafId = 0;
      lastTs = 0;
    }

    function measure() {
      const w = stage.clientWidth || 460;
      size = w;
      R = w * (w < 400 ? 0.335 : 0.36);
      svg.setAttribute("viewBox", `0 0 ${w} ${w}`);
      outline.setAttribute("cx", String(w / 2));
      outline.setAttribute("cy", String(w / 2));
      outline.setAttribute("r", String(R * 1.02));
      edgeG.setAttribute("transform", `translate(${w / 2} ${w / 2})`);
      stageOffX = stage.offsetLeft;
      stageOffY = stage.offsetTop;
      if (activeId != null) {
        cardW = card.offsetWidth || cardW;
        cardH = card.offsetHeight || cardH;
      }
      lastTs = 0;
      render(0.016, performance.now());
    }

    /* ---------------------------------------------------------------- lifecycle */
    if ("ResizeObserver" in window) {
      new ResizeObserver(() => {
        measure();
        wake();
      }).observe(stage);
    } else {
      window.addEventListener("resize", measure);
    }

    if ("IntersectionObserver" in window) {
      new IntersectionObserver(
        (entries) => {
          inView = entries.some((en) => en.isIntersecting);
          root.classList.toggle("is-paused", !inView);
          if (inView) wake();
          else sleep();
        },
        { rootMargin: "80px 0px" }
      ).observe(root);
    }

    document.addEventListener("visibilitychange", () => {
      pageVisible = !document.hidden;
      root.classList.toggle("is-hidden-tab", !pageVisible);
      if (pageVisible) wake();
      else sleep();
    });

    const onReduce = () => {
      reduced = mqReduce.matches;
      if (reduced) speed = 0;
      startTintCycle();
      wake();
    };
    const onDock = () => {
      docked = mqDock.matches;
      root.classList.toggle("is-docked", docked);
      card.style.left = "";
      card.style.top = "";
      wake();
    };
    const onHover = () => applyText();
    [
      [mqReduce, onReduce],
      [mqDock, onDock],
      [mqHover, onHover]
    ].forEach(([mq, fn]) => {
      if (mq.addEventListener) mq.addEventListener("change", fn);
      else if (mq.addListener) mq.addListener(fn);
    });

    window.addEventListener("openuu:langchange", applyText);

    root.classList.toggle("is-docked", docked);
    root.classList.add("is-ready");
    card.setAttribute("aria-hidden", "true");
    applyText();
    measure();
    startTintCycle();
    wake();
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", init);
  } else {
    init();
  }
})();
