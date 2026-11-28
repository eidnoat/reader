(function () {
  "use strict";

  const TEXTURE_URLS = {
    "paper-warm":
      "url(\"data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='120' height='120'><filter id='n'><feTurbulence type='fractalNoise' baseFrequency='0.8' numOctaves='2' stitchTiles='stitch'/></filter><rect width='120' height='120' filter='url(%23n)' opacity='0.14'/></svg>\")",
    linen:
      "url(\"data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='16' height='16'><path d='M0 8h16M8 0v16' stroke='%23887766' stroke-opacity='0.10' stroke-width='1'/></svg>\")",
    kraft:
      "url(\"data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='140' height='140'><filter id='k'><feTurbulence type='fractalNoise' baseFrequency='0.65' numOctaves='3'/></filter><rect width='140' height='140' fill='%23b58950' opacity='0.06'/><rect width='140' height='140' filter='url(%23k)' opacity='0.16'/></svg>\")",
  };

  let stageEl = null;
  let clipEl = null;
  let contentEl = null;
  let overlayEl = null;
  let scrollHintEl = null;
  let currentCfg = null;
  let pageIndex = 0;
  let pageTotal = 1;
  let stridePx = 1;
  let colWidthPx = 1;
  let gapPx = 24;
  let activeCols = 1;
  let winWidthPx = 360;
  let winHeightPx = 640;
  let clipLeftPx = 0;
  let clipTopPx = 0;
  let clipWidthPx = 1;
  let clipHeightPx = 1;
  let pendingNotes = [];
  let activeTouchId = null;
  let touchStartX = 0;
  let touchStartY = 0;
  let touchStartTime = 0;
  let lastMoveX = 0;
  let lastMoveTime = 0;
  let dragVelocity = 0;
  let hadSelectionAtTouchStart = false;
  let isPointerDown = false;
  let dragMode = null; // null | "hscroll"
  let dragAxisLocked = false;
  let dragIsHorizontal = false;
  let dragOrigPage = 0;
  let dragTargetPage = 0;
  let dragDir = 0;
  let dragAnimKind = "push";
  let dragProgress = 0;
  let scrollPullDir = 0;
  let scrollPullAmount = 0;
  let scrollPullStartY = null;
  let animRafId = null;
  let animWatchdogId = null;
  let activeAnimFinalize = null;
  let turnDom = null;
  let cachedStageClone = null;
  let turnCacheDirty = true;
  let hasDemotedTall = false;
  let selectionTimer = null;
  let mediaRelayoutTimer = null;
  let lastTtsNormIdx = 0;

  function effectiveAnim() {
    return currentCfg && currentCfg.pageTurnAnimation === "none" ? "none" : "push";
  }

  function invalidateTurnCache() {
    turnCacheDirty = true;
    cachedStageClone = null;
  }

  function ensureStage() {
    if (!stageEl || !clipEl || !contentEl) {
      stageEl = document.createElement("div");
      stageEl.id = "reader-stage";

      const texEl = document.createElement("div");
      texEl.className = "reader-paper-tex";

      clipEl = document.createElement("div");
      clipEl.id = "reader-clip";

      contentEl = document.createElement("div");
      contentEl.id = "reader-content";

      while (document.body.firstChild) {
        const node = document.body.firstChild;
        if (node.tagName === "SCRIPT") {
          document.body.removeChild(node);
        } else {
          contentEl.appendChild(node);
        }
      }

      clipEl.appendChild(contentEl);
      stageEl.appendChild(texEl);
      stageEl.appendChild(clipEl);
      document.body.appendChild(stageEl);
    }
    if (!overlayEl) {
      overlayEl = document.createElement("div");
      overlayEl.id = "reader-turn-overlay";
      document.body.appendChild(overlayEl);
    }
    if (!scrollHintEl) {
      scrollHintEl = document.createElement("div");
      scrollHintEl.id = "reader-scroll-hint";
      document.body.appendChild(scrollHintEl);
    }
    classifyImages();
    enhanceFootnotes();
  }

  function cleanFootnoteText(raw) {
    return String(raw || "")
      .replace(/[\s\u00A0]*(?:↩|↑|↵|\[?\s*(?:返回|回到正文|back)\s*\]?)+[\s\u00A0]*$/i, "")
      .trim();
  }

  function normalizedRectOf(el) {
    const w = Math.max(1, winWidthPx || window.innerWidth);
    const h = Math.max(1, winHeightPx || window.innerHeight);
    if (!el || !el.getBoundingClientRect) {
      return { cx: 0.5, top: 0.45, bottom: 0.5 };
    }
    const r = el.getBoundingClientRect();
    if (r.width === 0 && r.height === 0) {
      return { cx: 0.5, top: 0.45, bottom: 0.5 };
    }
    const cx = Math.max(0, Math.min(1, (r.left + r.right) / 2 / w));
    const top = Math.max(0, Math.min(1, r.top / h));
    const bottom = Math.max(top, Math.min(1, r.bottom / h));
    return { cx, top, bottom };
  }

  function resolveFootnoteMatch(link) {
    const rawHref = (link.getAttribute("href") || "").trim();
    if (!rawHref || /^(?:javascript|mailto|tel):/i.test(rawHref)) return null;
    const hashIdx = rawHref.indexOf("#");
    if (hashIdx < 0) return null;

    let id = rawHref.slice(hashIdx + 1);
    try {
      id = decodeURIComponent(id);
    } catch (_) {}
    if (!id) return null;

    const insideFootnoteContainer = !!link.closest(
      "[epub\\:type~='footnote'], [epub\\:type~='endnote'], [epub\\:type~='rearnote'], aside.footnote, div.footnote, ol.footnotes, ul.footnotes, li[id^='fn'], li[id^='note']"
    );
    if (insideFootnoteContainer) return null;

    const epubType = (link.getAttribute("epub:type") || "").toLowerCase();
    const linkCls = (link.getAttribute("class") || "").toLowerCase();
    const hasInlineMedia = !!link.querySelector("img, svg");
    const compactText = (link.textContent || "").replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "");
    const shortMarkerText = /^(\[\d+\]|\(\d+\)|\d{1,3}|[*†‡§]|注\d*|[①-⑳])$/.test(compactText);
    const inSupSub = !!link.closest("sup, sub") || !!link.querySelector("sup, sub");
    const isFootnoteId = /(?:^|[_-])(?:fn|ftn|note|zhushi|endnote|footnote|comment)/i.test(id);

    const pathPart = rawHref.slice(0, hashIdx);
    let isSameDoc = hashIdx === 0;
    if (!isSameDoc && link.pathname && link.pathname === window.location.pathname) {
      isSameDoc = true;
    }

    if (isSameDoc) {
      const target = document.getElementById(id) || document.querySelector("[name='" + CSS.escape(id) + "']");
      if (!target) return null;
      const targetType = (target.getAttribute("epub:type") || "").toLowerCase();
      const targetCls = (target.getAttribute("class") || "").toLowerCase();
      const cls = linkCls + " " + targetCls;
      const text = cleanFootnoteText(target.innerText || target.textContent || "");
      if (!text) return null;

      const matches =
        epubType.includes("footnote") ||
        epubType.includes("noteref") ||
        targetType.includes("footnote") ||
        targetType.includes("endnote") ||
        targetType.includes("rearnote") ||
        cls.includes("footnote") ||
        cls.includes("noteref") ||
        cls.includes("duokan") ||
        cls.includes("note") ||
        !!target.closest("aside") ||
        inSupSub ||
        shortMarkerText ||
        (hasInlineMedia && compactText.length <= 2 && text.length <= 2500) ||
        (isFootnoteId && text.length <= 2500);

      return matches && text.length <= 2500 ? { kind: "inline", id, text } : null;
    }

    // External chapter/notes HTML file with #fragment
    if (/^https?:/i.test(rawHref) && !rawHref.startsWith("https://reader.local/")) return null;
    const pathHasNote = /(?:footnote|endnote|zhushi|notes?)(?:[_-]?\d+)?\.x?html?$/i.test(pathPart);
    const matchesExternal =
      epubType.includes("noteref") ||
      epubType.includes("footnote") ||
      linkCls.includes("footnote") ||
      linkCls.includes("noteref") ||
      linkCls.includes("duokan") ||
      inSupSub ||
      shortMarkerText ||
      (hasInlineMedia && compactText.length <= 2) ||
      ((isFootnoteId || pathHasNote) && compactText.length <= 16);

    return matchesExternal && link.href
      ? { kind: "external", href: link.href, fragId: id }
      : null;
  }

  function enhanceFootnotes() {
    if (!contentEl) return;
    let fnCounter = 0;
    const links = contentEl.querySelectorAll("a[href]");
    for (const link of links) {
      if (link.closest("#reader-turn-overlay")) continue;
      if (link.dataset.readerFnEnhanced === "1") {
        fnCounter = Math.max(fnCounter, parseInt(link.dataset.fnNum || "0", 10) || fnCounter);
        continue;
      }
      const match = resolveFootnoteMatch(link);
      if (!match) continue;

      fnCounter += 1;
      link.dataset.readerFnEnhanced = "1";
      link.dataset.fnNum = String(fnCounter);
      if (match.kind === "inline") {
        link.dataset.readerFnBody = match.text;
      } else {
        link.dataset.readerFnExternal = "1";
        link.dataset.readerFnHref = match.href;
        link.dataset.readerFnFrag = match.fragId;
      }
      link.classList.add("reader-footnote-ref", "reader-inline-link");

      const compactText = (link.textContent || "").replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "");
      const icons = link.querySelectorAll("img, svg");
      if (icons.length > 0 && compactText.length <= 2) {
        for (const ic of icons) {
          ic.classList.add("reader-footnote-raw-icon");
          ic.classList.add("reader-inline-img");
          ic.classList.remove("reader-block-img");
        }
        link.classList.add("reader-fn-icon-replaced");
      } else {
        link.classList.add("reader-fn-text-ref");
      }
    }
    invalidateTurnCache();
  }

  function classifyImages() {
    if (!contentEl) return;
    const media = contentEl.querySelectorAll("img, svg");
    for (const el of media) {
      if (el.closest("#reader-turn-overlay")) continue;
      if (el.classList.contains("reader-footnote-raw-icon")) {
        el.classList.add("reader-inline-img");
        el.classList.remove("reader-block-img");
        continue;
      }
      const anchor = el.closest("a");
      const inSupSub = !!el.closest("sup, sub");
      const rawClass = (el.getAttribute("class") || "") + " " + (anchor ? anchor.getAttribute("class") || "" : "");
      const hasNoteClass = /footnote|noteref|note|icon|duokan/i.test(rawClass);
      const rect = el.getBoundingClientRect();
      const natW = el.naturalWidth || 0;
      const natH = el.naturalHeight || 0;
      const wAttr = parseInt(el.getAttribute("width") || "0", 10) || 0;
      const hAttr = parseInt(el.getAttribute("height") || "0", 10) || 0;
      const looksSmall =
        (natW > 0 && natW <= 96 && natH <= 96) ||
        (wAttr > 0 && wAttr <= 48) ||
        (hAttr > 0 && hAttr <= 48) ||
        (rect.width > 0 && rect.width <= 44 && rect.height > 0 && rect.height <= 44);

      const blockParent = el.closest("p, li, blockquote, h1, h2, h3, h4, h5, h6");
      let parentHasText = false;
      if (blockParent) {
        const txt = (blockParent.textContent || "").replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "");
        parentHasText = txt.length > 0;
      }

      const inAnchorFootnote =
        !!anchor &&
        ((anchor.getAttribute("href") || "").includes("#") || hasNoteClass) &&
        (looksSmall || parentHasText || natW === 0);

      const isInline =
        inSupSub ||
        hasNoteClass ||
        inAnchorFootnote ||
        (parentHasText && (looksSmall || (natW <= 128 && natH <= 128)));

      el.classList.remove("reader-inline-img", "reader-block-img");
      if (isInline) {
        el.classList.add("reader-inline-img");
        if (anchor) anchor.classList.add("reader-inline-link");
      } else {
        el.classList.add("reader-block-img");
        if (anchor) anchor.classList.remove("reader-inline-link");
      }
    }
  }

  function callNative(fn, ...args) {
    try {
      if (window.AndroidReaderBridge && typeof window.AndroidReaderBridge[fn] === "function") {
        window.AndroidReaderBridge[fn](...args);
      }
    } catch (_) {}
  }

  function injectCustomFont(assetId, familyName) {
    let styleEl = document.getElementById("reader-custom-font");
    if (!styleEl) {
      styleEl = document.createElement("style");
      styleEl.id = "reader-custom-font";
      document.head.appendChild(styleEl);
    }
    if (assetId && familyName) {
      const url = "https://reader.local/assets/font/" + encodeURIComponent(assetId);
      styleEl.textContent =
        "@font-face { font-family: '" + familyName.replace(/'/g, "") + "'; src: url('" + url + "'); font-display: swap; }";
    } else {
      styleEl.textContent = "";
    }
  }

  function collectTextNodes(root) {
    const nodes = [];
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, null);
    let n;
    while ((n = walker.nextNode())) {
      if (n.nodeValue && n.nodeValue.length > 0) {
        nodes.push(n);
      }
    }
    return nodes;
  }

  function findCharOffsetOfNode(targetNode, nodeOffset) {
    const nodes = collectTextNodes(contentEl);
    let acc = 0;
    for (const n of nodes) {
      if (n === targetNode) {
        return acc + Math.max(0, Math.min(nodeOffset, n.nodeValue.length));
      }
      acc += n.nodeValue.length;
    }
    return 0;
  }

  function rangeForCharOffsets(startChar, endChar) {
    const nodes = collectTextNodes(contentEl);
    const range = document.createRange();
    let acc = 0;
    let startSet = false;
    for (const n of nodes) {
      const nextAcc = acc + n.nodeValue.length;
      if (!startSet && startChar >= acc && startChar <= nextAcc) {
        range.setStart(n, startChar - acc);
        startSet = true;
      }
      if (startSet && endChar >= acc && endChar <= nextAcc) {
        range.setEnd(n, endChar - acc);
        return range;
      }
      acc = nextAcc;
    }
    return null;
  }

  function currentAnchorOffset() {
    if (!contentEl || !clipEl) return 0;
    const minLeft = clipLeftPx + 2;
    const maxRight = clipLeftPx + clipWidthPx - 2;
    const minTop = clipTopPx + 2;
    const maxBottom = Math.min(winHeightPx, clipTopPx + clipHeightPx + 6);
    const isPaginated = currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl";

    let searchRoot = contentEl;
    const blocks = contentEl.querySelectorAll("p, h1, h2, h3, h4, h5, h6, li, blockquote");
    for (const b of blocks) {
      const br = b.getBoundingClientRect();
      if (br.width === 0 && br.height === 0) continue;
      const inView = isPaginated
        ? br.right >= minLeft && br.left <= maxRight && br.bottom >= minTop && br.top <= maxBottom
        : br.bottom >= 8 && br.top < window.innerHeight;
      if (inView) {
        searchRoot = b;
        break;
      }
    }

    const nodes = collectTextNodes(searchRoot);
    for (const n of nodes) {
      if (!n.nodeValue.trim()) continue;
      const r = document.createRange();
      r.selectNodeContents(n);
      const rect = r.getBoundingClientRect();
      if (rect.width === 0 && rect.height === 0) continue;
      if (isPaginated) {
        if (rect.right >= minLeft && rect.left <= maxRight && rect.bottom >= minTop && rect.top <= maxBottom) {
          return findCharOffsetOfNode(n, 0);
        }
      } else {
        if (rect.bottom >= 8 && rect.top < window.innerHeight) {
          return findCharOffsetOfNode(n, 0);
        }
      }
    }
    return 0;
  }

  function clearMarks(cls) {
    if (!contentEl) return;
    const marks = Array.from(contentEl.querySelectorAll("mark." + cls));
    if (marks.length === 0) return;
    for (const m of marks) {
      const parent = m.parentNode;
      if (!parent) continue;
      while (m.firstChild) parent.insertBefore(m.firstChild, m);
      parent.removeChild(m);
      parent.normalize();
    }
    invalidateTurnCache();
  }

  function wrapCharRange(startChar, endChar, className, noteId) {
    const nodes = collectTextNodes(contentEl);
    let acc = 0;
    let wrapped = false;
    for (const n of nodes) {
      const len = n.nodeValue.length;
      const nodeStart = acc;
      const nodeEnd = acc + len;
      acc = nodeEnd;
      if (nodeEnd <= startChar || nodeStart >= endChar) continue;

      const s = Math.max(0, startChar - nodeStart);
      const e = Math.min(len, endChar - nodeStart);
      if (e <= s) continue;

      let target = n;
      if (s > 0) target = target.splitText(s);
      if (e - s < target.nodeValue.length) target.splitText(e - s);
      const mark = document.createElement("mark");
      mark.className = className;
      if (noteId) mark.dataset.noteId = noteId;
      target.parentNode.replaceChild(mark, target);
      mark.appendChild(target);
      wrapped = true;
    }
    if (wrapped) invalidateTurnCache();
  }

  function renderHighlightsInternal(notes) {
    pendingNotes = notes || [];
    clearMarks("reader-hl");
    for (const item of pendingNotes) {
      if (!item.locator || !item.locator.startsWith("range:")) continue;
      const parts = item.locator.slice(6).split(":");
      const startChar = parseInt(parts[0], 10);
      const endChar = parseInt(parts[1], 10);
      if (!Number.isFinite(startChar) || !Number.isFinite(endChar) || endChar <= startChar) continue;
      const cls =
        "reader-hl hl-" +
        (item.color || "yellow") +
        " style-" +
        (item.style || "highlight");
      wrapCharRange(startChar, endChar, cls, item.noteId);
    }
  }

  function demoteTallUnfragmentable(maxHeightPx) {
    if (!contentEl || hasDemotedTall) return;
    hasDemotedTall = true;
    const map = {
      "inline-block": "block",
      "inline-flex": "flex",
      "inline-grid": "grid",
      "inline-table": "table",
    };
    const candidates = contentEl.querySelectorAll("div, section, article, aside, table, figure, blockquote, p, span");
    for (const el of candidates) {
      if (
        el.classList.contains("reader-inline-img") ||
        el.classList.contains("reader-inline-link") ||
        el.classList.contains("reader-footnote-ref")
      ) {
        continue;
      }
      const cs = window.getComputedStyle(el);
      const rep = map[cs.display];
      if (rep && el.getBoundingClientRect().height > maxHeightPx) {
        el.style.setProperty("display", rep, "important");
      }
    }
  }

  function hasNonEmptySelection() {
    const sel = window.getSelection();
    return !!(sel && !sel.isCollapsed && sel.rangeCount > 0 && sel.toString().trim().length > 0);
  }

  function notifySelectionState() {
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || sel.rangeCount === 0 || !sel.toString().trim()) {
      callNative("onSelectionChanged", false, 0.5, 0.0, 0.0);
      return;
    }
    const rect = sel.getRangeAt(0).getBoundingClientRect();
    const w = Math.max(1, winWidthPx || window.innerWidth);
    const h = Math.max(1, winHeightPx || window.innerHeight);
    if (rect.width === 0 && rect.height === 0) {
      callNative("onSelectionChanged", true, 0.5, 0.45, 0.52);
      return;
    }
    const centerX = Math.max(0, Math.min(1, (rect.left + rect.right) / 2 / w));
    const topY = Math.max(0, Math.min(1, rect.top / h));
    const bottomY = Math.max(topY, Math.min(1, rect.bottom / h));
    callNative("onSelectionChanged", true, centerX, topY, bottomY);
  }

  function hideScrollHint() {
    scrollPullDir = 0;
    scrollPullAmount = 0;
    scrollPullStartY = null;
    if (scrollHintEl) {
      scrollHintEl.style.opacity = "0";
      scrollHintEl.style.display = "none";
    }
    if (stageEl && currentCfg && currentCfg.readingFlow === "scrolled") {
      stageEl.style.transform = "";
    }
  }

  function showScrollHint(dir, pulledPx) {
    if (!scrollHintEl) return;
    const text = dir > 0
      ? ((currentCfg && currentCfg.scrollNextHint) || "Release for next chapter")
      : ((currentCfg && currentCfg.scrollPrevHint) || "Release for previous chapter");
    scrollHintEl.textContent = text;
    if (dir > 0) {
      scrollHintEl.style.top = "";
      scrollHintEl.style.bottom = "18px";
    } else {
      scrollHintEl.style.bottom = "";
      scrollHintEl.style.top = "18px";
    }
    scrollHintEl.style.display = "block";
    scrollHintEl.style.opacity = pulledPx >= 64 ? "0.95" : "0.55";
  }

  function cancelOngoingAnimation() {
    if (animRafId !== null) {
      cancelAnimationFrame(animRafId);
      animRafId = null;
    }
    if (animWatchdogId !== null) {
      clearTimeout(animWatchdogId);
      animWatchdogId = null;
    }
    if (activeAnimFinalize) {
      const fin = activeAnimFinalize;
      activeAnimFinalize = null;
      fin();
    } else {
      clearTurnOverlay();
    }
  }

  function clearTurnOverlay() {
    turnDom = null;
    if (stageEl) {
      stageEl.style.transition = "";
      stageEl.style.transform = "";
    }
    if (overlayEl) {
      overlayEl.style.display = "none";
      overlayEl.innerHTML = "";
    }
  }

  function obtainCloneTemplate() {
    if (!turnCacheDirty && cachedStageClone) {
      return cachedStageClone;
    }
    const clone = contentEl.cloneNode(true);
    clone.removeAttribute("id");
    clone.className = "turn-page-clone";
    clone.querySelectorAll("[id]").forEach((el) => el.removeAttribute("id"));
    cachedStageClone = clone;
    turnCacheDirty = false;
    return clone;
  }

  function createFullPageSheet(forPageIndex) {
    const sheet = document.createElement("div");
    sheet.className = "turn-page-sheet";

    const tex = document.createElement("div");
    tex.className = "reader-paper-tex";
    sheet.appendChild(tex);

    const pClip = document.createElement("div");
    pClip.className = "turn-page-clip";
    pClip.style.left = clipLeftPx + "px";
    pClip.style.top = "0px";
    pClip.style.width = clipWidthPx + "px";
    pClip.style.height = winHeightPx + "px";

    const clone = obtainCloneTemplate().cloneNode(true);
    clone.style.position = "relative";
    clone.style.top = clipTopPx + "px";
    clone.style.transform = "translate3d(" + (-Math.round(forPageIndex * stridePx)) + "px, 0, 0)";

    pClip.appendChild(clone);
    sheet.appendChild(pClip);
    return sheet;
  }

  function setupTurnOverlay(targetPage) {
    clearTurnOverlay();
    if (!overlayEl || effectiveAnim() !== "push") return null;

    const sheet = document.createElement("div");
    sheet.className = "turn-push-sheet";
    sheet.appendChild(createFullPageSheet(targetPage));
    overlayEl.appendChild(sheet);
    overlayEl.style.display = "block";
    return { kind: "push", sheet };
  }

  function renderTurnOverlayProgress(dom, dir, p) {
    if (!dom) return;
    const W = Math.max(1, winWidthPx);
    const clamped = Math.max(0, Math.min(1, p));
    const stageTx = Math.round(dir > 0 ? -clamped * W : clamped * W);
    const sheetTx = stageTx + (dir > 0 ? W : -W);
    if (stageEl) {
      stageEl.style.transform = "translate3d(" + stageTx + "px, 0, 0)";
    }
    dom.sheet.style.transform = "translate3d(" + sheetTx + "px, 0, 0)";
  }

  function animateTurnTransition(dom, dir, fromP, toP, customDurationMs, onDone) {
    const duration = customDurationMs || 220;
    const startTs = performance.now();
    activeAnimFinalize = () => {
      if (animWatchdogId !== null) {
        clearTimeout(animWatchdogId);
        animWatchdogId = null;
      }
      onDone();
      clearTurnOverlay();
    };
    animWatchdogId = setTimeout(() => {
      if (activeAnimFinalize) {
        cancelOngoingAnimation();
      }
    }, duration + 180);

    const tick = (now) => {
      const t = Math.min(1, (now - startTs) / duration);
      const eased = 1 - Math.pow(1 - t, 3);
      const curP = fromP + (toP - fromP) * eased;
      renderTurnOverlayProgress(dom, dir, curP);
      if (t < 1) {
        animRafId = requestAnimationFrame(tick);
      } else {
        animRafId = null;
        const fin = activeAnimFinalize;
        activeAnimFinalize = null;
        if (fin) fin();
      }
    };
    animRafId = requestAnimationFrame(tick);
  }

  function recalcLayout(preserveOffset, silent) {
    if (!currentCfg || !clipEl || !contentEl) return;
    cancelOngoingAnimation();
    invalidateTurnCache();
    hideScrollHint();
    const anchor = preserveOffset ? currentAnchorOffset() : -1;
    const winW = Math.max(300, Math.floor(window.innerWidth));
    const winH = Math.max(200, Math.floor(window.innerHeight));
    winWidthPx = winW;
    winHeightPx = winH;

    const fontSizePx = Math.max(12, Math.round(currentCfg.fontSizeSp || 20));
    const lineHeightPx = Math.max(fontSizePx + 4, Math.round(fontSizePx * (currentCfg.lineHeight || 1.55)));
    document.documentElement.style.setProperty("--reader-font-size", fontSizePx + "px");
    document.documentElement.style.setProperty("--reader-line-height", lineHeightPx + "px");

    const mTop = Math.max(4, Math.round(currentCfg.marginTopDp ?? 12));
    const mBottom = Math.max(4, Math.round(currentCfg.marginBottomDp ?? 12));
    const mLeftBase = Math.max(8, Math.round(currentCfg.marginLeftDp ?? 18));
    const mRightBase = Math.max(8, Math.round(currentCfg.marginRightDp ?? 18));
    const maxW = Math.max(320, Math.round(currentCfg.maxLineWidthDp || 680));
    const hingeGap = Math.max(0, Math.round(currentCfg.hingeGapDp || 0));
    const isVertical = currentCfg.writingMode === "vertical-rl";
    const paginated = currentCfg.readingFlow === "paginated" && !isVertical;

    if (paginated) {
      activeCols = currentCfg.effectiveColumns === 2 ? 2 : 1;
      const rawAvailW = Math.max(160, winW - mLeftBase - mRightBase);
      const baseGap = Math.max(20, Math.round(currentCfg.columnGapDp || 40), hingeGap);
      gapPx = activeCols === 2 ? Math.min(baseGap, Math.floor(rawAvailW * 0.35)) : 24;
      const targetMaxW = activeCols === 2 ? Math.min(rawAvailW, maxW * 2 + gapPx) : Math.min(rawAvailW, maxW);
      colWidthPx = activeCols === 2 ? Math.max(100, Math.floor((targetMaxW - gapPx) / 2)) : Math.floor(targetMaxW);
      const exactClipW = activeCols === 2 ? colWidthPx * 2 + gapPx : colWidthPx;
      const leftPx = Math.max(0, Math.floor((winW - exactClipW) / 2));

      const rawAvailH = Math.max(120, winH - mTop - mBottom);
      const snapLines = !!(currentCfg.isTxt || currentCfg.overrideBookLayout);
      const exactClipH = snapLines
        ? Math.max(lineHeightPx, Math.floor(rawAvailH / lineHeightPx) * lineHeightPx)
        : rawAvailH;
      const topPx = Math.max(0, mTop + Math.floor((rawAvailH - exactClipH) / 2));

      clipLeftPx = leftPx;
      clipTopPx = topPx;
      clipWidthPx = exactClipW;
      clipHeightPx = exactClipH;

      window.scrollTo(0, 0);
      clipEl.style.position = "absolute";
      clipEl.style.left = leftPx + "px";
      clipEl.style.top = "0px";
      clipEl.style.width = exactClipW + "px";
      clipEl.style.height = winH + "px";
      clipEl.style.right = "";
      clipEl.style.bottom = "";

      contentEl.style.top = topPx + "px";
      contentEl.style.width = exactClipW + "px";
      contentEl.style.height = exactClipH + "px";
      contentEl.style.padding = "0";
      contentEl.style.maxWidth = "none";
      contentEl.style.columnCount = String(activeCols);
      contentEl.style.webkitColumnCount = String(activeCols);
      contentEl.style.columnWidth = colWidthPx + "px";
      contentEl.style.webkitColumnWidth = colWidthPx + "px";
      contentEl.style.columnGap = gapPx + "px";
      contentEl.style.webkitColumnGap = gapPx + "px";
      contentEl.style.transform = "translate3d(0, 0, 0)";

      document.documentElement.style.setProperty("--reader-col-width", colWidthPx + "px");
      document.documentElement.style.setProperty("--reader-col-height", Math.max(80, exactClipH - 8) + "px");

      classifyImages();
      demoteTallUnfragmentable(exactClipH);

      stridePx = exactClipW + gapPx;
      const totalCols = Math.max(
        activeCols,
        Math.round((contentEl.scrollWidth + gapPx) / (colWidthPx + gapPx))
      );
      pageTotal = Math.max(1, Math.ceil(totalCols / activeCols));

      if (anchor > 0) {
        const range = rangeForCharOffsets(anchor, anchor + 1);
        if (range) {
          const rect = range.getBoundingClientRect();
          const clipRect = clipEl.getBoundingClientRect();
          const relX = rect.left - clipRect.left;
          pageIndex = Math.max(0, Math.min(pageTotal - 1, Math.floor(relX / stridePx)));
        }
      } else {
        pageIndex = Math.max(0, Math.min(pageIndex, pageTotal - 1));
      }
      applyPageTransform(silent);
    } else {
      activeCols = 1;
      clipEl.style.position = "relative";
      clipEl.style.top = "";
      clipEl.style.bottom = "";
      clipEl.style.left = "";
      clipEl.style.right = "";
      clipEl.style.width = "";
      clipEl.style.height = "";
      if (overlayEl) overlayEl.style.display = "none";
      contentEl.style.top = "";
      contentEl.style.width = "";
      contentEl.style.height = "";
      contentEl.style.columnCount = "auto";
      contentEl.style.webkitColumnCount = "auto";
      contentEl.style.columnWidth = "auto";
      contentEl.style.webkitColumnWidth = "auto";
      contentEl.style.columnGap = "normal";
      contentEl.style.transform = "none";
      contentEl.style.maxWidth = isVertical ? "none" : maxW + "px";
      contentEl.style.padding = mTop + "px " + mRightBase + "px " + mBottom + "px " + mLeftBase + "px";
      document.documentElement.style.setProperty("--reader-col-width", Math.max(200, winW - mLeftBase - mRightBase) + "px");
      document.documentElement.style.setProperty("--reader-col-height", Math.max(160, winH - mTop - mBottom) + "px");
      classifyImages();
      pageTotal = Math.max(1, Math.ceil((isVertical ? document.documentElement.scrollWidth : document.documentElement.scrollHeight) / winH));
      if (!silent) notifyPosition();
    }
  }

  function applyPageTransform(silent) {
    if (!contentEl) return;
    contentEl.className = "anim-none";
    pageIndex = Math.max(0, Math.min(pageIndex, pageTotal - 1));
    const tx = -Math.round(pageIndex * stridePx);
    contentEl.style.transform = "translate3d(" + tx + "px, 0, 0)";
    if (!silent) notifyPosition();
  }

  function turnPaginatedPage(dir) {
    const targetPage = pageIndex + dir;
    if (targetPage < 0) {
      callNative("onChapterBoundary", -1);
      return;
    }
    if (targetPage >= pageTotal) {
      callNative("onChapterBoundary", 1);
      return;
    }

    cancelOngoingAnimation();
    if (effectiveAnim() === "none") {
      pageIndex = targetPage;
      applyPageTransform(false);
      return;
    }

    const dom = setupTurnOverlay(targetPage);
    if (!dom) {
      pageIndex = targetPage;
      applyPageTransform(false);
      return;
    }

    renderTurnOverlayProgress(dom, dir, 0);
    animateTurnTransition(dom, dir, 0, 1, 220, () => {
      pageIndex = targetPage;
      applyPageTransform(false);
    });
  }

  function notifyPosition() {
    let frac = 0;
    let cur = 1;
    let tot = pageTotal;
    if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
      cur = pageIndex + 1;
      tot = Math.max(1, pageTotal);
      frac = tot <= 1 ? 0 : pageIndex / (tot - 1);
    } else {
      const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
      const y = window.scrollY || 0;
      frac = Math.max(0, Math.min(1, y / maxScroll));
      tot = Math.max(1, Math.ceil(document.documentElement.scrollHeight / Math.max(1, window.innerHeight)));
      cur = Math.max(1, Math.min(tot, Math.floor(y / Math.max(1, window.innerHeight)) + 1));
    }
    const charOffset = currentAnchorOffset();
    callNative("onPositionChanged", cur, tot, frac, "char:" + charOffset);
  }

  function applySettingsInternal(configJson, preserveOffset, silent) {
    ensureStage();
    const cfg = typeof configJson === "string" ? JSON.parse(configJson) : configJson;
    currentCfg = cfg;

    const root = document.documentElement.style;
    root.setProperty("--reader-bg", cfg.bgHex || "#F6EFE1");
    root.setProperty("--reader-fg", cfg.fgHex || "#3A2E21");
    root.setProperty("--reader-accent", cfg.fgHex || "#1F1F1F");

    injectCustomFont(cfg.customFontId, cfg.customFontFamily);
    const primaryFamily = cfg.customFontFamily
      ? "'" + cfg.customFontFamily + "', "
      : "";
    const fallbackFamily = cfg.fontFamily === "sans-serif"
      ? "system-ui, 'Noto Sans CJK SC', sans-serif"
      : cfg.fontFamily === "monospace"
        ? "ui-monospace, monospace"
        : "Georgia, 'Noto Serif CJK SC', serif";
    root.setProperty("--reader-font-family", primaryFamily + fallbackFamily);

    root.setProperty("--reader-font-weight", String(cfg.fontWeight || 400));
    root.setProperty("--reader-para-spacing", (cfg.paragraphSpacingEm ?? 0.6) + "em");
    root.setProperty("--reader-indent", (cfg.textIndentEm ?? 2) + "em");
    root.setProperty("--reader-letter-spacing", (cfg.letterSpacingPx ?? 0.2) + "px");
    root.setProperty("--reader-align", cfg.textAlignment === "left" ? "left" : "justify");
    root.setProperty("--reader-hyphens", cfg.hyphenation ? "auto" : "none");

    const texId = cfg.backgroundTextureId || "none";
    const texUrl =
      texId === "none"
        ? "none"
        : TEXTURE_URLS[texId] ||
          "url('https://reader.local/assets/texture/" + encodeURIComponent(texId) + "')";
    root.setProperty("--reader-texture-url", texUrl);
    root.setProperty("--reader-texture-opacity", String(cfg.backgroundTextureOpacity ?? 0.35));

    const body = document.body;
    body.classList.toggle("is-txt", !!cfg.isTxt);
    body.classList.toggle("is-dark-theme", !!cfg.isDark);
    body.classList.toggle("mode-paginated", cfg.readingFlow === "paginated" && cfg.writingMode !== "vertical-rl");
    body.classList.toggle("mode-scrolled", cfg.readingFlow !== "paginated" || cfg.writingMode === "vertical-rl");
    body.classList.toggle("writing-vertical-rl", cfg.writingMode === "vertical-rl");
    body.classList.toggle("override-font", !!cfg.overrideBookFont || !!cfg.isTxt);
    body.classList.toggle("override-layout", !!cfg.overrideBookLayout || !!cfg.isTxt);
    body.classList.toggle("override-color", !!cfg.overrideBookColor || !!cfg.isTxt || !!cfg.isDark);
    body.classList.toggle("dark-dim-images", !!cfg.isDark && !!cfg.dimImagesInDark);
    body.classList.toggle("dark-invert-images", !!cfg.isDark && !!cfg.invertTransparentImagesInDark);

    recalcLayout(preserveOffset, silent);
    if (pendingNotes.length > 0) renderHighlightsInternal(pendingNotes);
  }

  function jumpToRangeInternal(range, silent) {
    if (!clipEl || !contentEl) return;
    cancelOngoingAnimation();
    const rect = range.getBoundingClientRect();
    if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
      const clipRect = clipEl.getBoundingClientRect();
      const curShift = pageIndex * stridePx;
      const absX = rect.left - clipRect.left + curShift;
      pageIndex = Math.max(0, Math.min(pageTotal - 1, Math.floor(absX / stridePx)));
      applyPageTransform(silent);
    } else {
      window.scrollTo(0, Math.max(0, window.scrollY + rect.top - 48));
      if (!silent) notifyPosition();
    }
  }

  function goToAnchorInternal(locator, silent) {
    cancelOngoingAnimation();
    if (!locator) {
      pageIndex = 0;
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        applyPageTransform(silent);
      } else {
        window.scrollTo(0, 0);
        if (!silent) notifyPosition();
      }
      return;
    }
    if (locator === "__LAST__") {
      pageIndex = Math.max(0, pageTotal - 1);
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        applyPageTransform(silent);
      } else {
        const scrollBottom = () => {
          const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
          window.scrollTo(0, maxScroll);
        };
        scrollBottom();
        requestAnimationFrame(() => {
          scrollBottom();
          if (!silent) notifyPosition();
        });
        if (!silent) notifyPosition();
      }
      return;
    }
    if (locator.startsWith("frac:")) {
      const f = Math.max(0, Math.min(1, parseFloat(locator.slice(5)) || 0));
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        pageIndex = Math.round(f * Math.max(0, pageTotal - 1));
        applyPageTransform(silent);
      } else {
        const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
        window.scrollTo(0, f * maxScroll);
        if (!silent) notifyPosition();
      }
      return;
    }
    if (locator.startsWith("char:")) {
      const offset = parseInt(locator.slice(5), 10) || 0;
      const range = rangeForCharOffsets(offset, offset + 1);
      if (range) {
        jumpToRangeInternal(range, silent);
        return;
      }
    } else if (locator.startsWith("range:")) {
      const s = parseInt(locator.slice(6).split(":")[0], 10) || 0;
      const range = rangeForCharOffsets(s, s + 1);
      if (range) {
        jumpToRangeInternal(range, silent);
        return;
      }
    } else {
      const el = document.getElementById(locator);
      if (el) {
        const r = document.createRange();
        r.selectNodeContents(el);
        jumpToRangeInternal(r, silent);
        return;
      }
    }
    pageIndex = 0;
    applyPageTransform(silent);
  }

  function scrollToSearchInternal(query, silent) {
    clearMarks("reader-search-hit");
    if (!query || !contentEl) return;
    const q = String(query).trim().toLowerCase();
    if (!q) return;
    const nodes = collectTextNodes(contentEl);
    const full = nodes.map((n) => n.nodeValue).join("").toLowerCase();
    const pos = full.indexOf(q);
    if (pos >= 0) {
      wrapCharRange(pos, pos + q.length, "reader-search-hit", null);
      const hit = contentEl.querySelector("mark.reader-search-hit");
      if (hit) {
        const r = document.createRange();
        r.selectNodeContents(hit);
        jumpToRangeInternal(r, silent);
      }
    }
  }

  function highlightTtsInternal(snippet, autoFollow, silent) {
    clearMarks("reader-tts-active");
    if (!snippet || !contentEl) return;
    const nodes = collectTextNodes(contentEl);
    let normAll = "";
    const normToRawStart = [];
    const normToRawEnd = [];
    let rawPos = 0;
    for (const n of nodes) {
      const s = n.nodeValue;
      for (let i = 0; i < s.length; i++) {
        const ch = s[i];
        if (!/[\s\u200B-\u200D\uFEFF]/.test(ch)) {
          normAll += ch.toLowerCase();
          normToRawStart.push(rawPos + i);
          normToRawEnd.push(rawPos + i + 1);
        }
      }
      rawPos += s.length;
    }
    const target = String(snippet).replace(/[\s\u200B-\u200D\uFEFF]+/g, "").toLowerCase();
    if (!target) return;

    const searchFrom = Math.max(0, lastTtsNormIdx - 40);
    let idx = normAll.indexOf(target, searchFrom);
    if (idx < 0) idx = normAll.indexOf(target);
    let matchLen = target.length;

    if (idx < 0) {
      for (const probeLen of [18, 10, 5]) {
        if (target.length < probeLen) continue;
        const probe = target.slice(0, probeLen);
        idx = normAll.indexOf(probe, searchFrom);
        if (idx < 0) idx = normAll.indexOf(probe);
        if (idx >= 0) {
          matchLen = probe.length;
          break;
        }
      }
    }

    if (idx >= 0 && idx + matchLen <= normToRawEnd.length) {
      lastTtsNormIdx = idx;
      const rawStart = normToRawStart[idx];
      const rawEnd = normToRawEnd[idx + matchLen - 1];
      wrapCharRange(rawStart, rawEnd, "reader-tts-active", null);
      if (autoFollow) {
        const hit = contentEl.querySelector("mark.reader-tts-active");
        if (hit) {
          const r = document.createRange();
          r.selectNodeContents(hit);
          jumpToRangeInternal(r, silent);
        }
      }
    }
  }

  function resetDragState() {
    isPointerDown = false;
    activeTouchId = null;
    dragMode = null;
    dragAxisLocked = false;
    dragIsHorizontal = false;
    turnDom = null;
    dragProgress = 0;
    dragVelocity = 0;
  }

  function abortDragAndRestore() {
    const wasHDrag = dragMode === "hscroll";
    const orig = dragOrigPage;
    hideScrollHint();
    cancelOngoingAnimation();
    clearTurnOverlay();
    if (wasHDrag) {
      pageIndex = Math.max(0, Math.min(pageTotal - 1, orig));
      applyPageTransform(true);
    } else if (stageEl) {
      stageEl.style.transition = "";
      stageEl.style.transform = "";
    }
    resetDragState();
  }

  function findTouchById(touchList, id) {
    if (!touchList || touchList.length === 0) return null;
    if (id === null || id === undefined) return touchList[0];
    for (let i = 0; i < touchList.length; i++) {
      if (touchList[i].identifier === id) return touchList[i];
    }
    return null;
  }

  function setupListeners() {
    document.addEventListener("touchstart", (e) => {
      if (e.touches.length !== 1) {
        abortDragAndRestore();
        return;
      }
      if (isPointerDown) {
        abortDragAndRestore();
      }
      cancelOngoingAnimation();
      hideScrollHint();

      const t = e.touches[0];
      activeTouchId = t.identifier;
      hadSelectionAtTouchStart = hasNonEmptySelection();
      touchStartX = t.clientX;
      touchStartY = t.clientY;
      touchStartTime = Date.now();
      lastMoveX = t.clientX;
      lastMoveTime = touchStartTime;
      dragVelocity = 0;
      isPointerDown = true;
      dragMode = null;
      dragAxisLocked = false;
      dragIsHorizontal = false;
      dragProgress = 0;
    }, { passive: true });

    document.addEventListener("touchmove", (e) => {
      if (!isPointerDown || e.touches.length !== 1 || !currentCfg) {
        if (e.touches.length > 1) abortDragAndRestore();
        return;
      }
      const touch = findTouchById(e.touches, activeTouchId);
      if (!touch) return;

      const curX = touch.clientX;
      const curY = touch.clientY;
      const dx = curX - touchStartX;
      const dy = curY - touchStartY;
      const isVertical = currentCfg.writingMode === "vertical-rl";
      const isPaginated = currentCfg.readingFlow === "paginated" && !isVertical;

      if (!isPaginated && !isVertical) {
        if (hasNonEmptySelection()) return;
        const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
        const y = window.scrollY || 0;
        const atTop = y <= 4;
        const atBottom = y >= maxScroll - 4;
        if (Math.abs(dy) > 10 && Math.abs(dy) >= Math.abs(dx)) {
          if (atBottom && dy < 0) {
            if (scrollPullDir !== 1 || scrollPullStartY === null) {
              scrollPullDir = 1;
              scrollPullStartY = curY;
            }
            scrollPullAmount = Math.max(0, scrollPullStartY - curY);
            showScrollHint(1, scrollPullAmount);
            if (stageEl) {
              const offset = -Math.round(Math.tanh(scrollPullAmount / 120) * 44);
              stageEl.style.transform = "translate3d(0, " + offset + "px, 0)";
            }
            return;
          }
          if (atTop && dy > 0) {
            if (scrollPullDir !== -1 || scrollPullStartY === null) {
              scrollPullDir = -1;
              scrollPullStartY = curY;
            }
            scrollPullAmount = Math.max(0, curY - scrollPullStartY);
            showScrollHint(-1, scrollPullAmount);
            if (stageEl) {
              const offset = Math.round(Math.tanh(scrollPullAmount / 120) * 44);
              stageEl.style.transform = "translate3d(0, " + offset + "px, 0)";
            }
            return;
          }
        }
        if (scrollPullDir !== 0) hideScrollHint();
        return;
      }

      if (!isPaginated) return;

      if (hasNonEmptySelection() && !(Math.abs(dx) > 48 && Math.abs(dx) > Math.abs(dy) * 1.3)) {
        return;
      }

      const now = Date.now();
      const dtMove = now - lastMoveTime;
      if (dtMove > 0 && dtMove < 120) {
        dragVelocity = (curX - lastMoveX) / dtMove;
      }
      lastMoveX = curX;
      lastMoveTime = now;

      if (!dragAxisLocked) {
        if (Math.abs(dx) < 8 && Math.abs(dy) < 8) return;
        dragAxisLocked = true;
        dragIsHorizontal = Math.abs(dx) > Math.abs(dy) * 1.1;
        if (!dragIsHorizontal) return;
      }
      if (!dragIsHorizontal) return;

      if (hasNonEmptySelection()) {
        window.ReaderBridge.clearSelection();
        hadSelectionAtTouchStart = false;
      }

      const dir = dx < 0 ? 1 : -1;
      const targetPage = pageIndex + dir;
      if (!dragMode) {
        dragAnimKind = effectiveAnim();
        dragOrigPage = pageIndex;
        dragTargetPage = targetPage;
        dragDir = dir;
        dragMode = "hscroll";
        if (targetPage >= 0 && targetPage < pageTotal && dragAnimKind === "push") {
          cancelOngoingAnimation();
          turnDom = setupTurnOverlay(dragTargetPage);
        }
      }

      if (dragTargetPage < 0 || dragTargetPage >= pageTotal) {
        if (dragAnimKind === "push" && stageEl) {
          const damped = Math.tanh(dx / 120) * 38;
          stageEl.style.transform = "translate3d(" + Math.round(damped) + "px, 0, 0)";
        }
        return;
      }

      if (turnDom) {
        const directedDx = dragDir > 0 ? Math.max(0, -dx) : Math.max(0, dx);
        dragProgress = Math.max(0, Math.min(1, directedDx / Math.max(1, winWidthPx)));
        renderTurnOverlayProgress(turnDom, dragDir, dragProgress);
      }
    }, { passive: true });

    document.addEventListener("touchend", (e) => {
      const touch = findTouchById(e.changedTouches, activeTouchId);
      if (!touch) {
        abortDragAndRestore();
        return;
      }
      const dx = touch.clientX - touchStartX;
      const dy = touch.clientY - touchStartY;
      const dt = Date.now() - touchStartTime;
      const hadHDrag = dragMode === "hscroll";
      const curDom = turnDom;
      const curOrig = dragOrigPage;
      const curTarget = dragTargetPage;
      const curDir = dragDir;
      const curProgress = dragProgress;
      const curVel = dragVelocity;
      const hadSelAtStart = hadSelectionAtTouchStart;
      const pullDir = scrollPullDir;
      const pullAmt = scrollPullAmount;
      resetDragState();
      hideScrollHint();

      if (hasNonEmptySelection()) {
        if (hadHDrag && curOrig >= 0) {
          clearTurnOverlay();
          pageIndex = Math.max(0, Math.min(pageTotal - 1, curOrig));
          applyPageTransform(true);
        }
        if (hadSelAtStart && Math.abs(dx) < 12 && Math.abs(dy) < 12 && dt < 340) {
          window.ReaderBridge.clearSelection();
          return;
        }
        if (Math.abs(dx) > 48 && Math.abs(dx) > Math.abs(dy) * 1.3 && dt < 900) {
          window.ReaderBridge.clearSelection();
        } else {
          notifySelectionState();
          return;
        }
      }

      const isVertical = currentCfg && currentCfg.writingMode === "vertical-rl";
      const paginated = currentCfg && currentCfg.readingFlow === "paginated" && !isVertical;

      if (!paginated && !isVertical && pullDir !== 0) {
        if (pullAmt >= 64) {
          callNative("onChapterBoundary", pullDir);
          return;
        }
      }

      if (paginated && (hadHDrag || (Math.abs(dx) > 32 && Math.abs(dx) > Math.abs(dy) * 1.15 && dt < 1200))) {
        const dir = hadHDrag ? curDir : (dx < 0 ? 1 : -1);
        const directionalVel = dir > 0 ? -curVel : curVel;
        const committed = hadHDrag
          ? (curProgress > 0.22 || directionalVel > 0.35 || (dt < 360 && Math.abs(dx) > 24))
          : (Math.abs(dx) > 36 || (dt < 260 && Math.abs(dx) > 16));
        const boundaryPage = hadHDrag ? curTarget : (pageIndex + dir);

        if (boundaryPage < 0 || boundaryPage >= pageTotal) {
          if (committed) {
            clearTurnOverlay();
            if (hadHDrag && curOrig >= 0) {
              pageIndex = curOrig;
              applyPageTransform(true);
            }
            callNative("onChapterBoundary", dir);
          } else if (stageEl) {
            stageEl.style.transition = "transform 160ms ease-out";
            stageEl.style.transform = "translate3d(0, 0, 0)";
            setTimeout(() => {
              if (!isPointerDown && stageEl) {
                stageEl.style.transition = "";
              }
            }, 170);
          }
          return;
        }

        if (hadHDrag && curDom) {
          const domRef = curDom;
          const remainingFrac = committed ? Math.max(0, 1 - curProgress) : curProgress;
          const dur = Math.max(110, Math.min(250, Math.round(remainingFrac * 240)));
          if (committed) {
            animateTurnTransition(domRef, curDir, curProgress, 1, dur, () => {
              pageIndex = curTarget;
              applyPageTransform(false);
            });
          } else {
            animateTurnTransition(domRef, curDir, curProgress, 0, dur, () => {
              pageIndex = curOrig;
              applyPageTransform(true);
            });
          }
          return;
        }

        if (committed) {
          turnPaginatedPage(dir);
        } else if (hadHDrag) {
          clearTurnOverlay();
          pageIndex = curOrig;
          applyPageTransform(true);
        }
        return;
      }

      if (Math.abs(dx) < 12 && Math.abs(dy) < 12 && dt < 380) {
        const target = e.target;
        if (target && target.closest) {
          const hl = target.closest("mark.reader-hl");
          if (hl && hl.dataset.noteId) {
            callNative("onHighlightTap", hl.dataset.noteId);
            return;
          }
          const link = target.closest("a[href]");
          if (link) {
            return;
          }
          const img = target.closest("img");
          if (img && img.src && !img.classList.contains("reader-inline-img")) {
            const rect = img.getBoundingClientRect();
            if (rect.width >= 48 || rect.height >= 48) {
              callNative("onImageTap", img.src);
              return;
            }
          }
        }
        const nx = touch.clientX / Math.max(1, window.innerWidth);
        const ny = touch.clientY / Math.max(1, window.innerHeight);
        callNative("onTap", nx, ny);
      }
    }, { passive: true });

    document.addEventListener("touchcancel", abortDragAndRestore, { passive: true });
    window.addEventListener("blur", abortDragAndRestore);
    document.addEventListener("visibilitychange", () => {
      if (document.hidden || !document.hidden) abortDragAndRestore();
    });

    document.addEventListener("click", (e) => {
      const link = e.target && e.target.closest ? e.target.closest("a[href]") : null;
      if (!link) return;
      const rawHref = (link.getAttribute("href") || "").trim();
      const rect = normalizedRectOf(link);

      if (link.classList.contains("reader-footnote-ref")) {
        e.preventDefault();
        const label = (link.innerText || "").trim() || ("#" + (link.dataset.fnNum || ""));
        if (link.dataset.readerFnBody) {
          callNative("onFootnoteTap", label, link.dataset.readerFnBody, rect.cx, rect.top, rect.bottom);
          return;
        }
        if (link.dataset.readerFnExternal === "1" && link.dataset.readerFnHref) {
          const fnHref = link.dataset.readerFnHref;
          const fragId = link.dataset.readerFnFrag || "";
          fetch(fnHref)
            .then((r) => (r.ok ? r.text() : ""))
            .then((html) => {
              if (!html) {
                callNative("onInternalLink", rawHref);
                return;
              }
              const doc = new DOMParser().parseFromString(html, "text/html");
              let target = fragId ? doc.getElementById(fragId) : null;
              if (!target && fragId) {
                target = doc.querySelector("[name='" + CSS.escape(fragId) + "']");
              }
              const body = target ? cleanFootnoteText(target.textContent || "") : "";
              if (body && body.length <= 2500) {
                callNative("onFootnoteTap", label, body, rect.cx, rect.top, rect.bottom);
              } else {
                callNative("onInternalLink", rawHref);
              }
            })
            .catch(() => callNative("onInternalLink", rawHref));
          return;
        }
      }

      if (rawHref.startsWith("#")) {
        e.preventDefault();
        const fn = resolveFootnoteMatch(link);
        if (fn && fn.kind === "inline") {
          const label = (link.innerText || "").trim();
          callNative("onFootnoteTap", label, fn.text, rect.cx, rect.top, rect.bottom);
          return;
        }
        let id = rawHref.slice(1);
        try {
          id = decodeURIComponent(id);
        } catch (_) {}
        if (id && document.getElementById(id)) {
          window.ReaderBridge.goToAnchor(id);
        }
      } else if (!/^https?:/i.test(rawHref) || rawHref.startsWith("https://reader.local/")) {
        e.preventDefault();
        callNative("onInternalLink", rawHref);
      } else {
        e.preventDefault();
      }
    });

    document.addEventListener("selectionchange", () => {
      if (selectionTimer) clearTimeout(selectionTimer);
      selectionTimer = setTimeout(notifySelectionState, 90);
    });

    let scrollTimer = null;
    window.addEventListener("scroll", () => {
      if (currentCfg && currentCfg.readingFlow === "scrolled") {
        if (scrollTimer) clearTimeout(scrollTimer);
        scrollTimer = setTimeout(notifyPosition, 150);
      }
    }, { passive: true });

    window.addEventListener("resize", () => {
      if (!isPointerDown && currentCfg) {
        recalcLayout(true, false);
      }
    });

    if (document.fonts && document.fonts.ready) {
      document.fonts.ready.then(() => {
        if (currentCfg && !isPointerDown) recalcLayout(true, false);
      });
    }
    const imgs = contentEl ? contentEl.querySelectorAll("img") : [];
    for (const img of imgs) {
      if (!img.complete) {
        img.addEventListener("load", () => {
          classifyImages();
          invalidateTurnCache();
          if (mediaRelayoutTimer) clearTimeout(mediaRelayoutTimer);
          mediaRelayoutTimer = setTimeout(() => {
            if (currentCfg && !isPointerDown) recalcLayout(true, false);
          }, 80);
        }, { once: true });
      }
    }
  }

  window.ReaderBridge = {
    initChapter(configJson, notesJson, anchor, searchQuery, ttsSnippet, ttsAutoFollow) {
      lastTtsNormIdx = 0;
      hasDemotedTall = false;
      cancelOngoingAnimation();
      invalidateTurnCache();
      ensureStage();
      const notes = typeof notesJson === "string" ? JSON.parse(notesJson || "[]") : (notesJson || []);
      pendingNotes = notes;
      applySettingsInternal(configJson, false, true);
      goToAnchorInternal(anchor || "", true);
      if (searchQuery) scrollToSearchInternal(searchQuery, true);
      if (ttsSnippet) highlightTtsInternal(ttsSnippet, ttsAutoFollow !== false, true);
      notifyPosition();
    },

    applySettings(configJson) {
      applySettingsInternal(configJson, currentCfg !== null, false);
    },

    nextPage() {
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        turnPaginatedPage(1);
      } else {
        const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
        if ((window.scrollY || 0) >= maxScroll - 4) {
          callNative("onChapterBoundary", 1);
        } else {
          window.scrollBy({ top: window.innerHeight * 0.88, behavior: "smooth" });
        }
      }
    },

    prevPage() {
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        turnPaginatedPage(-1);
      } else {
        if ((window.scrollY || 0) <= 4) {
          callNative("onChapterBoundary", -1);
        } else {
          window.scrollBy({ top: -window.innerHeight * 0.88, behavior: "smooth" });
        }
      }
    },

    goToLastPage() {
      recalcLayout(false, true);
      pageIndex = Math.max(0, pageTotal - 1);
      applyPageTransform(false);
    },

    goToFraction(frac) {
      recalcLayout(false, true);
      const clamped = Math.max(0, Math.min(1, Number(frac) || 0));
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        pageIndex = Math.round(clamped * Math.max(0, pageTotal - 1));
        applyPageTransform(false);
      } else {
        const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
        window.scrollTo(0, clamped * maxScroll);
        notifyPosition();
      }
    },

    goToAnchor(locator) {
      goToAnchorInternal(locator, false);
    },

    scrollToSearchQuery(query) {
      scrollToSearchInternal(query, false);
    },

    renderHighlights(notesJson) {
      ensureStage();
      const notes = typeof notesJson === "string" ? JSON.parse(notesJson) : notesJson;
      renderHighlightsInternal(notes);
    },

    getSelectionJson() {
      const sel = window.getSelection();
      if (!sel || sel.isCollapsed || sel.rangeCount === 0) return "";
      const quote = sel.toString().trim();
      if (!quote) return "";
      const range = sel.getRangeAt(0);
      const startChar = findCharOffsetOfNode(range.startContainer, range.startOffset);
      const endChar = findCharOffsetOfNode(range.endContainer, range.endOffset);
      return JSON.stringify({
        quote,
        startChar: Math.min(startChar, endChar),
        endChar: Math.max(startChar, endChar),
      });
    },

    getVisibleAnchorSnippet() {
      if (!contentEl || !clipEl) return "";
      const start = currentAnchorOffset();
      const nodes = collectTextNodes(contentEl);
      let acc = 0;
      let buf = "";
      for (const n of nodes) {
        const len = n.nodeValue.length;
        const end = acc + len;
        if (end > start) {
          const sliceStart = Math.max(0, start - acc);
          buf += n.nodeValue.slice(sliceStart);
          if (buf.replace(/\s+/g, "").length >= 40) break;
        }
        acc = end;
      }
      return buf.trim().slice(0, 60);
    },

    clearSelection() {
      const sel = window.getSelection();
      if (sel) sel.removeAllRanges();
      hadSelectionAtTouchStart = false;
      callNative("onSelectionChanged", false, 0.5, 0.0, 0.0);
    },

    clearTtsHighlight() {
      clearMarks("reader-tts-active");
    },

    highlightTtsText(snippet, autoFollow) {
      highlightTtsInternal(snippet, autoFollow, false);
    },

    recoverInputState() {
      abortDragAndRestore();
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        window.scrollTo(0, 0);
        applyPageTransform(true);
      }
    },
  };

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", () => {
      ensureStage();
      setupListeners();
      callNative("onBridgeReady");
    });
  } else {
    ensureStage();
    setupListeners();
    callNative("onBridgeReady");
  }
})();
