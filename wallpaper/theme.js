/* ============================================================================
   theme.js — Zero-dependency runtime for:
   - 6-stage kinetic character reveal (.kc / .ki / .divider-ki)
   - Per-character hover hue wave ([data-hue] + optional data-span)
   ============================================================================ */

(function (global) {
  const PALETTE = ["#ff3d8b", "#ff7a1a", "#ffc21a", "#2fdc6a", "#2fa8ff", "#9a6bff"];
  const reducedMotion = () => window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  let revealTimers = [];

  function wrapChars(root) {
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        if (!node.nodeValue || !node.nodeValue.trim()) return NodeFilter.FILTER_REJECT;
        if (node.parentElement && node.parentElement.closest("[data-no-kc], svg, script, style, .kc")) {
          return NodeFilter.FILTER_REJECT;
        }
        return NodeFilter.FILTER_ACCEPT;
      }
    });

    const nodes = [];
    let n;
    while ((n = walker.nextNode())) nodes.push(n);

    nodes.forEach((node) => {
      const frag = document.createDocumentFragment();
      for (const ch of node.nodeValue) {
        if (ch === " " || ch === "\n" || ch === "\t") {
          frag.appendChild(document.createTextNode(ch));
        } else {
          const span = document.createElement("span");
          span.className = "kc";
          span.textContent = ch;
          frag.appendChild(span);
        }
      }
      node.parentNode.replaceChild(frag, node);
    });
  }

  function replayKinetic(root = document.body) {
    revealTimers.forEach((id) => clearTimeout(id));
    revealTimers = [];

    if (reducedMotion()) {
      root.setAttribute("data-kinetic-ready", "true");
      return;
    }

    const chars = Array.from(root.querySelectorAll(".kc"));
    const items = Array.from(root.querySelectorAll(".ki"));

    chars.forEach((ch) => {
      ch.setAttribute("data-stage", "0");
      ch.style.setProperty("--kc", PALETTE[Math.floor(Math.random() * PALETTE.length)]);
    });
    items.forEach((el) => el.setAttribute("data-hidden", "true"));
    root.setAttribute("data-kinetic-ready", "true");

    chars.forEach((ch, idx) => {
      const start = Math.min(idx * 2.2, 680) + Math.random() * 55;
      revealTimers.push(setTimeout(() => ch.setAttribute("data-stage", "1"), start));
      revealTimers.push(setTimeout(() => ch.setAttribute("data-stage", "2"), start + 50));
      revealTimers.push(setTimeout(() => ch.setAttribute("data-stage", "3"), start + 100));
      revealTimers.push(setTimeout(() => ch.setAttribute("data-stage", "4"), start + 150));
      revealTimers.push(setTimeout(() => ch.setAttribute("data-stage", "5"), start + 205));
      revealTimers.push(setTimeout(() => ch.removeAttribute("data-stage"), start + 285));
    });

    items.forEach((el, idx) => {
      revealTimers.push(setTimeout(() => el.removeAttribute("data-hidden"), 130 + idx * 50));
    });
  }

  function showAllImmediate(root = document.body) {
    revealTimers.forEach((id) => clearTimeout(id));
    revealTimers = [];
    root.setAttribute("data-kinetic-ready", "true");
    root.querySelectorAll(".kc").forEach((ch) => ch.removeAttribute("data-stage"));
    root.querySelectorAll(".ki").forEach((el) => el.removeAttribute("data-hidden"));
  }

  function initHoverWave(root = document) {
    if (reducedMotion()) return;

    root.querySelectorAll("[data-hue]").forEach((el) => {
      if (el.dataset.hueBound) return;
      el.dataset.hueBound = "1";
      let timers = [];
      el.addEventListener("pointerenter", () => {
        timers.forEach((id) => clearTimeout(id));
        timers = [];
        const hue = el.getAttribute("data-hue");
        const span = Number(el.getAttribute("data-span") || 24);
        const chars = el.querySelectorAll(".kc");

        chars.forEach((ch, i) => {
          const delay = i * 14;
          const color =
            hue === "mono"
              ? "#e6e6e6"
              : `hsl(${(Number(hue) + (i / Math.max(chars.length, 1)) * span) % 360}, 96%, 64%)`;
          ch.style.setProperty("--kc", color);
          timers.push(setTimeout(() => ch.setAttribute("data-stage", "2"), delay));
          timers.push(setTimeout(() => ch.setAttribute("data-stage", "4"), delay + 45));
          timers.push(setTimeout(() => ch.setAttribute("data-stage", "5"), delay + 95));
        });
      });

      el.addEventListener("pointerleave", () => {
        timers.forEach((id) => clearTimeout(id));
        timers = [];
        el.querySelectorAll(".kc").forEach((ch) => ch.removeAttribute("data-stage"));
      });
    });
  }

  function initAll(root = document.body, opts = {}) {
    wrapChars(root);
    initHoverWave(root);
    if (opts.kinetic === false) showAllImmediate(root);
    else replayKinetic(root);
  }

  global.EditorialTheme = {
    wrapChars,
    replayKinetic,
    showAllImmediate,
    initHoverWave,
    initAll
  };
})(window);
