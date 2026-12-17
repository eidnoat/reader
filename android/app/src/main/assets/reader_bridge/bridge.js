(function () {
  "use strict";

  const READER_ORIGIN =
    window.location && window.location.hostname === "reader.local"
      ? window.location.protocol + "//reader.local"
      : "https://reader.local";

  function isReaderLocalUrl(raw) {
    return /^(?:https?|reader):\/\/reader\.local\//i.test(String(raw || ""));
  }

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
  let trackEl = null;
  let contentEl = null;
  let spineClipEl = null;
  let spineEl = null;
  let selLayerEl = null;
  let selRectsEl = null;
  let selStartHandleEl = null;
  let selEndHandleEl = null;
  let scrollHintEl = null;
  let maxClipScrollLeft = 0;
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
  let contentLeftPx = 0;
  let currentContentTx = 0;
  let pendingNotes = [];
  // Vocabulary markers: { lemma -> { depth, forms } } plus the last applied schema.
  let pendingVocabLexicon = null;
  let appliedVocabKey = "";
  let activeTouchId = null;
  let touchStartX = 0;
  let touchStartY = 0;
  let touchStartTime = 0;
  let lastMoveX = 0;
  let lastMoveY = 0;
  let lastMoveTime = 0;
  let dragVelocity = 0;
  let dragRawDx = 0;
  let dragDeadZoneOffset = 0;
  let dragSamples = [];
  let dragBaseTx = null;
  let hadSelectionAtTouchStart = false;
  let isPointerDown = false;
  let dragMode = null; // null | "hscroll"
  let dragAxisLocked = false;
  let dragIsHorizontal = false;
  let dragStartPage = 0;
  let scrollPullDir = 0;
  let scrollPullAmount = 0;
  let scrollPullStartY = null;
  let animRafId = null;
  let animWatchdogId = null;
  let activeAnimFinalize = null;
  let activeTrackAnim = null;
  let activeSpineAnim = null;
  let pendingPositionNotify = false;
  let touchHeartbeatTimer = null;
  let boundaryInFlight = false;
  let boundaryTimerId = null;
  let pendingRelayout = false;
  let lastRelayoutMetricsKey = "";
  let lastRelayoutLoadedFontCount = -1;
  let hasDemotedTall = false;
  let stageContentEnhanced = false;
  let hasMediaInContent = false;
  let imagesClassifiedOnce = false;
  let leafDivsTagged = false;
  let inlineLineHeightsStripped = false;
  let selectionTimer = null;
  let selectionMenuTimer = null;
  let wasSelectionActive = false;
  let lastSelectionSig = "";
  let menuDismissedForHandleDrag = false;
  let touchStartedInsideSelection = false;
  let savedRetapRange = null;
  let lastRetapRange = null;
  let lastActiveSelectionRange = null;
  let lastRetapSelectionMs = 0;
  let customSelActive = false;
  let customSelStart = 0;
  let customSelEnd = 0;
  let customRenderedRects = [];
  let customStartHandleGeom = null;
  let customEndHandleGeom = null;
  let customDragHandle = null; // null | "start" | "end" | "longpress"
  let customDragAnchorStart = 0;
  let customDragAnchorEnd = 0;
  let customDragOffsetY = 0;
  let customLongPressTimer = null;
  let customLongPressActive = false;
  let customTapInsideSel = false;
  let customSuppressClickUntil = 0;
  let pageCharCache = null;
  let textOffsetCache = null;
  let cachedWordSegmenter = null;
  let mediaRelayoutTimer = null;
  let lastTtsNormIdx = 0;
  let lastTtsEndNormIdx = 0;
  let lastTtsTarget = "";
  let lastTouchEndMs = 0;
  let lastWheelFlipMs = 0;
  let lastAppliedConfigStr = "";
  let macDragActive = false;
  let macDragRawDx = 0;
  let mouseDownX = 0;
  let mouseDownY = 0;
  let hadSelectionAtMouseDown = false;
  let documentRevealed = false;
  let revealTimerId = null;
  let pinnedToLast = false;
  let pinnedRestoreAnchor = "";
  let resizeAnchor = -1;
  let programmaticScrollUntil = 0;
  let lastScrollMoveMs = 0;
  let lastClampedScrollY = 0;
  let lastScrollBoundaryMs = 0;
  let wheelOverscrollDir = 0;
  let wheelOverscrollAccum = 0;
  let wheelOverscrollCount = 0;
  let wheelOverscrollFirstMs = 0;
  let wheelOverscrollLastMs = 0;
  let wheelOverscrollHintTimer = null;
  let lastUserNavNotifyMs = 0;

  function markProgrammaticScroll(durationMs) {
    programmaticScrollUntil = Math.max(programmaticScrollUntil, Date.now() + (durationMs || 350));
  }

  function notifyUserNavigate() {
    const now = Date.now();
    if (now - lastUserNavNotifyMs < 120) return;
    lastUserNavNotifyMs = now;
    callNative("onUserNavigate");
  }

  function resetWheelOverscroll(shouldHideHint) {
    wheelOverscrollDir = 0;
    wheelOverscrollAccum = 0;
    wheelOverscrollCount = 0;
    wheelOverscrollFirstMs = 0;
    if (wheelOverscrollHintTimer) {
      clearTimeout(wheelOverscrollHintTimer);
      wheelOverscrollHintTimer = null;
    }
    if (shouldHideHint) hideScrollHint();
  }

  function effectiveAnim() {
    return "push";
  }

  function measureViewport() {
    const docW = document.documentElement ? document.documentElement.clientWidth : 0;
    const docH = document.documentElement ? document.documentElement.clientHeight : 0;
    const stageW = stageEl ? stageEl.clientWidth : 0;
    const stageH = stageEl ? stageEl.clientHeight : 0;
    const rawW = stageW > 0 ? stageW : (docW > 0 ? docW : window.innerWidth);
    const rawH = stageH > 0 ? stageH : (docH > 0 ? docH : window.innerHeight);
    const winW = Math.max(300, Math.floor(window.innerWidth > 0 ? Math.min(window.innerWidth, rawW) : rawW));
    const winH = Math.max(200, Math.floor(window.innerHeight > 0 ? Math.min(window.innerHeight, rawH) : rawH));
    return { winW, winH };
  }

  function updateSpineTransform(tx, snap) {
    if (!spineEl || activeCols !== 2 || stridePx <= 0) return;
    const base = Math.round(-tx / stridePx);
    const relTx = tx + base * stridePx;
    const px = snap ? Math.round(relTx) : Number(relTx.toFixed(2));
    spineEl.style.transform = "translate3d(" + px + "px, 0, 0)";
  }

  function isAnimationRunning() {
    return animRafId !== null || activeTrackAnim !== null;
  }

  function schedulePendingPositionFlush() {
    if (!pendingPositionNotify) return;
    setTimeout(() => {
      if (pendingPositionNotify && !isPointerDown && !isAnimationRunning()) {
        notifyPosition();
      }
    }, 0);
  }

  function setContentTx(tx, snap) {
    const val = snap ? Math.round(tx) : tx;
    currentContentTx = val;
    if (trackEl) {
      const px = snap ? val : Number(val.toFixed(2));
      trackEl.style.transform = "translate3d(" + px + "px, 0, 0)";
    }
    if (snap) {
      pageCharCache = null;
    }
    updateSpineTransform(val, snap);
  }

  function notifyFirstPaintReady() {
    requestAnimationFrame(() => {
      requestAnimationFrame(() => {
        callNative("onFirstPaintReady");
      });
    });
  }

  function revealDocument() {
    if (revealTimerId !== null) {
      clearTimeout(revealTimerId);
      revealTimerId = null;
    }
    const useNativeReveal = Boolean(currentCfg && currentCfg.nativeFirstPaint);
    if (documentRevealed) {
      if (document.body) document.body.style.opacity = "1";
      notifyFirstPaintReady();
      return;
    }
    documentRevealed = true;
    const boot = document.getElementById("reader-boot-style");
    if (boot && boot.parentNode) {
      boot.parentNode.removeChild(boot);
    }
    if (useNativeReveal) {
      if (document.body) {
        document.body.style.transition = "none";
        document.body.style.opacity = "1";
      }
      notifyFirstPaintReady();
      return;
    }
    if (document.body) {
      document.body.style.transition = "opacity 120ms ease-out";
      document.body.style.opacity = "0";
    }
    requestAnimationFrame(() => {
      if (document.body) {
        document.body.style.opacity = "1";
      }
      notifyFirstPaintReady();
    });
  }

  function triggerChapterBoundary(dir) {
    if (boundaryInFlight) return;
    boundaryInFlight = true;
    if (boundaryTimerId !== null) clearTimeout(boundaryTimerId);
    boundaryTimerId = setTimeout(() => {
      boundaryInFlight = false;
      boundaryTimerId = null;
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        applyPageTransform(true);
      }
    }, 600);
    callNative("onChapterBoundary", dir);
  }

  function resetShellBox(el) {
    if (!el || !el.style) return;
    el.style.setProperty("margin", "0", "important");
    el.style.setProperty("padding", "0", "important");
    el.style.setProperty("border", "0", "important");
    el.style.setProperty("box-sizing", "border-box", "important");
    el.style.setProperty("min-width", "0", "important");
    el.style.setProperty("min-height", "0", "important");
    el.style.setProperty("max-height", "none", "important");
    el.style.setProperty("float", "none", "important");
  }

  function ensureStage() {
    if (!stageEl || !clipEl || !trackEl || !contentEl) {
      stageEl = document.createElement("div");
      stageEl.id = "reader-stage";
      resetShellBox(stageEl);

      const texEl = document.createElement("div");
      texEl.className = "reader-paper-tex";
      resetShellBox(texEl);

      clipEl = document.createElement("div");
      clipEl.id = "reader-clip";
      resetShellBox(clipEl);

      trackEl = document.createElement("div");
      trackEl.id = "reader-track";
      resetShellBox(trackEl);

      contentEl = document.createElement("div");
      contentEl.id = "reader-content";
      resetShellBox(contentEl);

      while (document.body.firstChild) {
        const node = document.body.firstChild;
        if (node.tagName === "SCRIPT" || node.tagName === "STYLE") {
          if (node.id === "reader-boot-style") {
            document.head.appendChild(node);
          } else {
            document.body.removeChild(node);
          }
        } else {
          contentEl.appendChild(node);
        }
      }

      trackEl.appendChild(contentEl);
      clipEl.appendChild(trackEl);
      spineClipEl = document.createElement("div");
      spineClipEl.id = "reader-spine-clip";
      resetShellBox(spineClipEl);
      spineEl = document.createElement("div");
      spineEl.id = "reader-spine";
      resetShellBox(spineEl);
      spineClipEl.appendChild(spineEl);
      stageEl.appendChild(texEl);
      stageEl.appendChild(clipEl);
      stageEl.appendChild(spineClipEl);

      selLayerEl = document.createElement("div");
      selLayerEl.id = "reader-sel-layer";
      resetShellBox(selLayerEl);
      selRectsEl = document.createElement("div");
      selRectsEl.id = "reader-sel-rects";
      resetShellBox(selRectsEl);

      selStartHandleEl = document.createElement("div");
      selStartHandleEl.id = "reader-sel-handle-start";
      selStartHandleEl.className = "reader-sel-handle reader-sel-handle-start";
      resetShellBox(selStartHandleEl);
      const startBar = document.createElement("div");
      startBar.className = "reader-sel-handle-bar";
      const startKnob = document.createElement("div");
      startKnob.className = "reader-sel-handle-knob";
      selStartHandleEl.appendChild(startBar);
      selStartHandleEl.appendChild(startKnob);

      selEndHandleEl = document.createElement("div");
      selEndHandleEl.id = "reader-sel-handle-end";
      selEndHandleEl.className = "reader-sel-handle reader-sel-handle-end";
      resetShellBox(selEndHandleEl);
      const endBar = document.createElement("div");
      endBar.className = "reader-sel-handle-bar";
      const endKnob = document.createElement("div");
      endKnob.className = "reader-sel-handle-knob";
      selEndHandleEl.appendChild(endBar);
      selEndHandleEl.appendChild(endKnob);

      selLayerEl.appendChild(selRectsEl);
      selLayerEl.appendChild(selStartHandleEl);
      selLayerEl.appendChild(selEndHandleEl);
      stageEl.appendChild(selLayerEl);

      document.body.appendChild(stageEl);
    }
    if (!scrollHintEl) {
      scrollHintEl = document.createElement("div");
      scrollHintEl.id = "reader-scroll-hint";
      scrollHintEl.style.setProperty("margin", "0", "important");
      document.body.appendChild(scrollHintEl);
    }
  }

  function tagLeafDivs() {
    if (!contentEl || leafDivsTagged) return;
    leafDivsTagged = true;
    const divs = contentEl.getElementsByTagName("div");
    for (let i = 0; i < divs.length; i++) {
      const d = divs[i];
      if (!d.querySelector("p, div, h1, h2, h3, h4, h5, h6, ul, ol, blockquote, section, article")) {
        d.classList.add("reader-leaf-div");
      }
    }
  }

  function enhanceStageContentOnce(isTxt) {
    if (stageContentEnhanced || !contentEl) return;
    stageContentEnhanced = true;
    if (isTxt) {
      hasMediaInContent = false;
      imagesClassifiedOnce = true;
      leafDivsTagged = true;
      inlineLineHeightsStripped = true;
      hasDemotedTall = true;
      return;
    }
    hasMediaInContent = Boolean(contentEl.querySelector("img, svg"));
    imagesClassifiedOnce = !hasMediaInContent;
    enhanceFootnotes();
    tagLeafDivs();
  }

  function cleanFootnoteText(raw) {
    return String(raw || "")
      .replace(/[\s\u00A0]*(?:↩|↑|↵|«|‹|\[?\s*(?:返回|回到正文|back)\s*\]?)+[\s\u00A0]*$/i, "")
      .trim();
  }

  function isShortFootnoteMarker(txt) {
    const compact = String(txt || "").replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "");
    if (!compact) return false;
    return /^(\[\d+\]|\(\d+\)|（\d+）|【\d+】|\d{1,3}[.、:：]?|[*†‡§]|注\d*|[①-⑳])$/.test(compact);
  }

  function isLinkAtBlockStart(link) {
    let block = link.closest("p, li, dd, aside, blockquote");
    if (!block) {
      const div = link.closest("div");
      if (div && div.querySelectorAll("p, li").length <= 2) {
        block = div;
      }
    }
    if (!block) return false;
    let beforeCompact = "";
    try {
      const r = document.createRange();
      r.setStart(block, 0);
      r.setEndBefore(link);
      beforeCompact = r.toString().replace(/[\s\u00A0\u200B-\u200D\uFEFF\[\]()（）【】]/g, "");
    } catch (_) {
      return false;
    }
    const blockCompact = (block.textContent || "").replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "");
    const linkCompact = (link.textContent || "").replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "");
    const afterLen = blockCompact.length - beforeCompact.length - linkCompact.length;
    return beforeCompact.length <= 1 && afterLen >= 4;
  }

  function hasMutualBackReference(target, linkEl) {
    const linkIds = new Set();
    if (linkEl.id) linkIds.add(linkEl.id);
    if (linkEl.getAttribute("name")) linkIds.add(linkEl.getAttribute("name"));
    const hostWithId = linkEl.closest("[id]");
    if (hostWithId && hostWithId.id) linkIds.add(hostWithId.id);
    if (linkIds.size === 0) return false;

    const candidates = [];
    if (target.tagName === "A" && target.getAttribute("href")) {
      candidates.push(target);
    }
    if (target.querySelectorAll) {
      const inner = target.querySelectorAll("a[href]");
      for (const a of inner) candidates.push(a);
    }
    for (const a of candidates) {
      const href = a.getAttribute("href") || "";
      const hashIdx = href.indexOf("#");
      if (hashIdx < 0) continue;
      let frag = href.slice(hashIdx + 1);
      try {
        frag = decodeURIComponent(frag);
      } catch (_) {}
      if (linkIds.has(frag)) return true;
    }
    return false;
  }

  function isBacklinkElement(link, target, id) {
    const epubType = (link.getAttribute("epub:type") || "").toLowerCase();
    const role = (link.getAttribute("role") || "").toLowerCase();
    const linkCls = (link.getAttribute("class") || "").toLowerCase();
    const compactText = (link.textContent || "").replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "");

    if (epubType.includes("backlink") || role.includes("doc-backlink")) return true;
    if (/(?:backlink|fn[-_]?back|footnote[-_]?back|endnote[-_]?back|noteback|return)/i.test(linkCls)) return true;
    if (/^(↩|↑|↵|«|‹|返回|回到正文|back)$/i.test(compactText)) return true;

    if (
      link.closest(
        "[epub\\:type~='footnote'], [epub\\:type~='endnote'], [epub\\:type~='rearnote'], aside.footnote, .footnotes, .endnotes, div.footnote, div.endnote, div.notes, p.footnote, p.endnote, li[id^='fn'], li[id^='note']"
      )
    ) {
      return true;
    }

    if (target) {
      const targetPrecedes = Boolean(link.compareDocumentPosition(target) & Node.DOCUMENT_POSITION_PRECEDING);
      const targetCompact = (target.textContent || "").replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "");
      const targetIsInlineRef =
        /^(A|SUP|SUB|SPAN)$/i.test(target.tagName) &&
        (!targetCompact || isShortFootnoteMarker(targetCompact));
      if (targetPrecedes && (isLinkAtBlockStart(link) || targetIsInlineRef || hasMutualBackReference(target, link))) {
        return true;
      }
      if (
        /(?:^|[_-])(?:fnref|ftnref|noteref|ref|back|bnote)(?:\d|$)/i.test(id) &&
        !target.closest("aside, ol.footnotes, ul.footnotes")
      ) {
        return true;
      }
    } else {
      const curPath = window.location.pathname || "";
      const curIsNotesFile = /(?:footnote|endnote|zhushi|notes?)(?:[_-]?\d+)?\.x?html?$/i.test(curPath);
      if (
        curIsNotesFile &&
        (isLinkAtBlockStart(link) || /(?:^|[_-])(?:fnref|ftnref|noteref|ref|back|bnote)(?:\d|$)/i.test(id))
      ) {
        return true;
      }
    }
    return false;
  }

  function extractNodeTextWithBreaks(el) {
    const parts = [];
    const walk = (node) => {
      if (node.nodeType === Node.TEXT_NODE) {
        parts.push(node.nodeValue || "");
      } else if (node.nodeType === Node.ELEMENT_NODE) {
        const tag = node.tagName;
        if (tag === "BR") {
          parts.push("\n");
          return;
        }
        const isBlock = /^(P|DIV|LI|DD|BLOCKQUOTE|H[1-6])$/i.test(tag);
        if (isBlock && parts.length > 0 && !String(parts[parts.length - 1]).endsWith("\n")) {
          parts.push("\n");
        }
        for (const ch of node.childNodes) walk(ch);
        if (isBlock && parts.length > 0 && !String(parts[parts.length - 1]).endsWith("\n")) {
          parts.push("\n");
        }
      }
    };
    walk(el);
    return parts.join("").replace(/\n{3,}/g, "\n\n").trim();
  }

  function extractFootnoteBody(target, linkEl) {
    if (!target) return "";
    const targetRawText = (target.innerText || target.textContent || "").trim();
    const targetCompact = targetRawText.replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "");
    const inlineTag = /^(A|SPAN|SUP|SUB|B|STRONG|EM|I|SMALL|LABEL)$/i.test(target.tagName);

    let noteNode = target;
    if (inlineTag || !targetCompact || isShortFootnoteMarker(targetRawText) || targetCompact.length <= 12) {
      const preferredBlock = target.closest("aside, li, dd, p, blockquote");
      if (preferredBlock) {
        noteNode = preferredBlock;
      } else {
        const div = target.closest("div");
        if (div && div.querySelectorAll("p, li").length <= 3 && (div.textContent || "").trim().length <= 2500) {
          noteNode = div;
        }
      }
    }

    const clone = noteNode.cloneNode(true);
    const targetId = target.getAttribute("id") || target.getAttribute("name") || "";
    const linkIds = new Set();
    if (linkEl) {
      if (linkEl.id) linkIds.add(linkEl.id);
      if (linkEl.getAttribute("name")) linkIds.add(linkEl.getAttribute("name"));
      const host = linkEl.closest("[id]");
      if (host && host.id) linkIds.add(host.id);
    }

    const innerLinks = clone.querySelectorAll("a");
    for (const a of innerLinks) {
      const aType = (a.getAttribute("epub:type") || "").toLowerCase();
      const aRole = (a.getAttribute("role") || "").toLowerCase();
      const aCls = (a.getAttribute("class") || "").toLowerCase();
      const aHref = (a.getAttribute("href") || "").trim();
      const aCompact = (a.textContent || "").replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "");
      const hashFrag = aHref.includes("#") ? decodeURIComponentSafe(aHref.split("#")[1]) : "";

      const pointsBack =
        aType.includes("backlink") ||
        aRole.includes("doc-backlink") ||
        /(?:backlink|back|return)/i.test(aCls) ||
        /^(↩|↑|↵|«|‹|返回|回到正文|back)$/i.test(aCompact) ||
        (hashFrag && (linkIds.has(hashFrag) || hashFrag === targetId));

      if (pointsBack || (isShortFootnoteMarker(aCompact) && aHref.includes("#"))) {
        a.remove();
      }
    }

    let body = extractNodeTextWithBreaks(clone);
    body = cleanFootnoteText(body);

    const linkCompact = linkEl ? (linkEl.textContent || "").replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "") : "";
    body = body
      .replace(/^[\s\u00A0]*(?:\[\d+\]|\(\d+\)|（\d+）|【\d+】|\d{1,3}[.、:：]|[*†‡§]|[①-⑳])[\s\u00A0]*/, "")
      .trim();

    if (!body || body.length > 2500) return "";
    const bodyCompact = body.replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "");
    if (!bodyCompact || isShortFootnoteMarker(body) || (linkCompact && bodyCompact === linkCompact)) {
      return "";
    }
    return body;
  }

  function decodeURIComponentSafe(s) {
    try {
      return decodeURIComponent(s || "");
    } catch (_) {
      return String(s || "");
    }
  }

  function resolveEpubRelativeHref(link, rawHref) {
    try {
      const u = new URL(link.href || rawHref, window.location.href);
      if (u.hostname === "reader.local") {
        const m = u.pathname.match(/^\/book\/[^/]+\/epub\/(.*)$/);
        if (m) {
          return decodeURIComponentSafe(m[1]) + (u.hash || "");
        }
      }
    } catch (_) {}
    return rawHref;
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

    const id = decodeURIComponentSafe(rawHref.slice(hashIdx + 1));
    if (!id) return null;

    const epubType = (link.getAttribute("epub:type") || "").toLowerCase();
    const linkCls = (link.getAttribute("class") || "").toLowerCase();
    const hasInlineMedia = !!link.querySelector("img, svg");
    const compactText = (link.textContent || "").replace(/[\s\u00A0\u200B-\u200D\uFEFF]/g, "");
    const shortMarkerText = isShortFootnoteMarker(compactText);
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
      if (isBacklinkElement(link, target, id)) return null;

      const targetType = (target.getAttribute("epub:type") || "").toLowerCase();
      const targetCls = (target.getAttribute("class") || "").toLowerCase();
      const cls = linkCls + " " + targetCls;
      const body = extractFootnoteBody(target, link);
      if (!body) return null;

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
        (hasInlineMedia && compactText.length <= 2) ||
        isFootnoteId;

      return matches ? { kind: "inline", id, text: body } : null;
    }

    if (/^(?:https?|reader):/i.test(rawHref) && !isReaderLocalUrl(rawHref)) return null;
    if (isBacklinkElement(link, null, id)) return null;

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
  }

  function classifyImages() {
    if (!contentEl) return;
    const media = contentEl.querySelectorAll("img, svg");
    for (const el of media) {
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
      } else if (
        window.webkit &&
        window.webkit.messageHandlers &&
        window.webkit.messageHandlers.readerBridge
      ) {
        window.webkit.messageHandlers.readerBridge.postMessage({ fn, args });
      }
    } catch (_) {}
  }

  function notifyPageHint() {
    if (window.AndroidReaderBridge && typeof window.AndroidReaderBridge.onPageHint === "function") {
      try {
        window.AndroidReaderBridge.onPageHint(pageIndex + 1, Math.max(1, pageTotal));
      } catch (_) {}
    }
  }

  function injectBuiltinFont(fontFamily) {
    const oldStyle = document.getElementById("reader-builtin-font");
    if (oldStyle && oldStyle.parentNode) {
      oldStyle.parentNode.removeChild(oldStyle);
    }
    const existingLink = document.getElementById("reader-builtin-font-link");
    if (fontFamily === "lxgw-wenkai") {
      const href = READER_ORIGIN + "/bridge/fonts/lxgw-wenkai.css";
      if (existingLink) {
        if (existingLink.getAttribute("href") !== href) {
          existingLink.setAttribute("href", href);
        }
        return;
      }
      const linkEl = document.createElement("link");
      linkEl.id = "reader-builtin-font-link";
      linkEl.rel = "stylesheet";
      linkEl.href = href;
      document.head.appendChild(linkEl);
    } else if (existingLink && existingLink.parentNode) {
      existingLink.parentNode.removeChild(existingLink);
    }
  }

  function countLoadedFonts() {
    try {
      if (!document.fonts) return -1;
      let count = 0;
      document.fonts.forEach((f) => {
        if (f && f.status === "loaded") count += 1;
      });
      return count;
    } catch (_) {
      return -1;
    }
  }

  function injectCustomFont(assetId, familyName) {
    let styleEl = document.getElementById("reader-custom-font");
    if (!styleEl) {
      styleEl = document.createElement("style");
      styleEl.id = "reader-custom-font";
      document.head.appendChild(styleEl);
    }
    if (assetId && familyName) {
      const url = READER_ORIGIN + "/assets/font/" + encodeURIComponent(assetId);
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

  function invalidateTextOffsetCache() {
    textOffsetCache = null;
  }

  function getTextOffsetMap() {
    if (textOffsetCache || !contentEl) return textOffsetCache;
    const map = new WeakMap();
    const walker = document.createTreeWalker(contentEl, NodeFilter.SHOW_TEXT, null);
    let acc = 0;
    let n;
    while ((n = walker.nextNode())) {
      const len = n.nodeValue ? n.nodeValue.length : 0;
      if (len > 0) {
        map.set(n, acc);
        acc += len;
      }
    }
    textOffsetCache = map;
    return map;
  }

  function findCharOffsetOfNode(targetNode, nodeOffset) {
    if (!contentEl || !targetNode) return 0;
    if (targetNode.nodeType === Node.TEXT_NODE) {
      const map = getTextOffsetMap();
      const base = map ? map.get(targetNode) : undefined;
      if (typeof base === "number") {
        const len = targetNode.nodeValue ? targetNode.nodeValue.length : 0;
        return base + Math.max(0, Math.min(nodeOffset, len));
      }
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
    const nodes = collectTextNodes(contentEl);
    const r = document.createRange();
    try {
      const maxOff = targetNode.childNodes ? targetNode.childNodes.length : 0;
      r.setStart(targetNode, Math.max(0, Math.min(nodeOffset || 0, maxOff)));
      r.collapse(true);
    } catch (_) {
      return 0;
    }
    let acc = 0;
    for (const n of nodes) {
      const nr = document.createRange();
      nr.selectNodeContents(n);
      if (r.compareBoundaryPoints(Range.START_TO_START, nr) <= 0) {
        return acc;
      }
      acc += n.nodeValue.length;
    }
    return acc;
  }

  function firstNonZeroRangeRect(range) {
    if (!range) return null;
    const rects = range.getClientRects ? range.getClientRects() : null;
    if (rects && rects.length > 0) {
      for (let i = 0; i < rects.length; i++) {
        if (rects[i].width > 0 && rects[i].height > 0) return rects[i];
      }
      for (let i = 0; i < rects.length; i++) {
        if (rects[i].width > 0 || rects[i].height > 0) return rects[i];
      }
    }
    const br = range.getBoundingClientRect();
    if (br && (br.width > 0 || br.height > 0)) return br;
    return null;
  }

  function rangeForCharOffsets(startChar, endChar) {
    if (!contentEl) return null;
    const nodes = collectTextNodes(contentEl);
    let totalLen = 0;
    for (const n of nodes) totalLen += n.nodeValue.length;
    if (totalLen === 0) return null;
    const s = Math.max(0, Math.min(startChar, totalLen - 1));
    const e = Math.max(s + 1, Math.min(endChar, totalLen));
    const range = document.createRange();
    let acc = 0;
    let startSet = false;
    for (const n of nodes) {
      const nextAcc = acc + n.nodeValue.length;
      if (!startSet && s >= acc && s < nextAcc) {
        range.setStart(n, s - acc);
        startSet = true;
      }
      if (startSet && e > acc && e <= nextAcc) {
        range.setEnd(n, e - acc);
        return range;
      }
      acc = nextAcc;
    }
    return null;
  }

  function currentAnchorOffset(forPageIndex) {
    if (!contentEl || !clipEl) return -1;
    const isPaginated = currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl";
    const targetPageIdx = typeof forPageIndex === "number" ? forPageIndex : pageIndex;
    const shiftX = isPaginated
      ? (currentContentTx - (-Math.round(targetPageIdx * stridePx)))
      : 0;
    const minLeft = clipLeftPx + shiftX + 2;
    const maxRight = clipLeftPx + shiftX + clipWidthPx - 2;
    const minTop = clipTopPx + 2;
    const maxBottom = Math.min(winHeightPx, clipTopPx + clipHeightPx + 6);

    const findVisibleCharIn = (root) => {
      const nodes = collectTextNodes(root);
      for (const n of nodes) {
        if (!n.nodeValue.trim()) continue;
        const r = document.createRange();
        r.selectNodeContents(n);
        const rect = r.getBoundingClientRect();
        if (rect.width === 0 && rect.height === 0) continue;
        if (isPaginated) {
          if (rect.right >= minLeft && rect.left <= maxRight && rect.bottom >= minTop && rect.top <= maxBottom) {
            const len = n.nodeValue.length;
            if (rect.left >= minLeft - 2) {
              let firstVis = 0;
              while (firstVis < len && /\s/.test(n.nodeValue[firstVis])) firstVis += 1;
              if (firstVis < len) {
                return findCharOffsetOfNode(n, firstVis);
              }
              continue;
            }
            if (len <= 1) {
              continue;
            }
            let lo = 0;
            let hi = len - 1;
            let best = -1;
            const chRange = document.createRange();
            while (lo <= hi) {
              const mid = (lo + hi) >> 1;
              chRange.setStart(n, mid);
              chRange.setEnd(n, mid + 1);
              const cr = firstNonZeroRangeRect(chRange);
              if (!cr) {
                lo = mid + 1;
                continue;
              }
              if (cr.left >= minLeft - 2) {
                best = mid;
                hi = mid - 1;
              } else {
                lo = mid + 1;
              }
            }
            if (best >= 0) {
              while (best < len && /\s/.test(n.nodeValue[best])) best += 1;
              if (best < len) {
                return findCharOffsetOfNode(n, best);
              }
            }
          }
        } else {
          if (rect.bottom >= 8 && rect.top < window.innerHeight) {
            const len = n.nodeValue.length;
            if (rect.top >= 8 || len <= 1) {
              let firstVis = 0;
              while (firstVis < len && /\s/.test(n.nodeValue[firstVis])) firstVis += 1;
              if (firstVis < len) {
                return findCharOffsetOfNode(n, firstVis);
              }
              continue;
            }
            let lo = 0;
            let hi = len - 1;
            let best = 0;
            const chRange = document.createRange();
            while (lo <= hi) {
              const mid = (lo + hi) >> 1;
              chRange.setStart(n, mid);
              chRange.setEnd(n, mid + 1);
              const cr = firstNonZeroRangeRect(chRange);
              if (!cr) {
                lo = mid + 1;
                continue;
              }
              if (cr.bottom >= 8 && cr.top >= 0) {
                best = mid;
                hi = mid - 1;
              } else {
                lo = mid + 1;
              }
            }
            while (best < len && /\s/.test(n.nodeValue[best])) best += 1;
            if (best < len) {
              return findCharOffsetOfNode(n, best);
            }
          }
        }
      }
      return -1;
    };

    const blocks = contentEl.querySelectorAll("p, h1, h2, h3, h4, h5, h6, li, blockquote");
    let searchedBinaryBlocks = false;
    if (isPaginated && blocks.length > 64) {
      let lo = 0;
      let hi = blocks.length - 1;
      while (lo < hi) {
        const mid = (lo + hi) >> 1;
        let probe = mid;
        let r = blocks[probe].getBoundingClientRect();
        while (probe < hi && r.width === 0 && r.height === 0) {
          probe += 1;
          r = blocks[probe].getBoundingClientRect();
        }
        if (r.width === 0 && r.height === 0) {
          hi = mid;
        } else if (r.right < minLeft) {
          lo = probe + 1;
        } else {
          hi = mid;
        }
      }
      for (let i = Math.max(0, lo - 4); i < blocks.length; i++) {
        const b = blocks[i];
        const br = b.getBoundingClientRect();
        if (br.width === 0 && br.height === 0) continue;
        if (br.right >= minLeft && br.left <= maxRight && br.bottom >= minTop && br.top <= maxBottom) {
          searchedBinaryBlocks = true;
          const off = findVisibleCharIn(b);
          if (off >= 0) return off;
        }
        if (br.left > maxRight + stridePx) break;
      }
    }
    if (!searchedBinaryBlocks) {
      for (const b of blocks) {
        const br = b.getBoundingClientRect();
        if (br.width === 0 && br.height === 0) continue;
        const inView = isPaginated
          ? br.right >= minLeft && br.left <= maxRight && br.bottom >= minTop && br.top <= maxBottom
          : br.bottom >= 8 && br.top < window.innerHeight;
        if (inView) {
          const off = findVisibleCharIn(b);
          if (off >= 0) return off;
        }
      }
    }

    return findVisibleCharIn(contentEl);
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
    invalidatePageCharCache();
    invalidateTextOffsetCache();
  }

  function wrapCharRange(startChar, endChar, className, noteId) {
    const nodes = collectTextNodes(contentEl);
    let acc = 0;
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
    }
    invalidatePageCharCache();
    invalidateTextOffsetCache();
  }

  // ----- Vocabulary markers -------------------------------------------------
  //
  // Matching runs here, in the renderer, because `book_fts` uses a different
  // text coordinate system than the DOM (see the design docs). We tokenize the
  // concatenated text nodes with a constant cost regex and look each token up
  // in a Map, which keeps cost independent of lexicon size.
  const VOCAB_TOKEN_RE = /[A-Za-z]+(?:['\u2019\-][A-Za-z]+)*/g;
  const VOCAB_MARK_CLASS = "reader-vocab";

  // Vocabulary sentences are sliced in Rust, which cannot see the DOM. Hand it
  // a window of renderer text plus the selection's offset inside that window,
  // so `sentence_at` can find the real sentence boundaries.
  const VOCAB_CONTEXT_RADIUS = 600;

  function vocabContextFor(minChar, maxChar) {
    if (!contentEl) return null;
    const nodes = collectTextNodes(contentEl);
    let text = "";
    for (const n of nodes) text += n.nodeValue;
    if (!text) return null;
    const start = Math.max(0, minChar - VOCAB_CONTEXT_RADIUS);
    const end = Math.min(text.length, maxChar + VOCAB_CONTEXT_RADIUS);
    // Offsets are character based, which equals UTF-16 units for the BMP text
    // we care about; the Rust side works on the same string we hand it.
    return {
      contextText: text.slice(start, end),
      contextStart: minChar - start,
      contextEnd: maxChar - start,
    };
  }

  function vocabTapPayload(mark) {
    const lemma = mark.dataset.vocabLemma || "";
    if (!contentEl) return lemma;
    const nodes = collectTextNodes(contentEl);
    let fullText = "";
    let startChar = -1;
    let endChar = -1;
    for (const n of nodes) {
      const offset = fullText.length;
      const val = n.nodeValue;
      fullText += val;
      if (mark.contains(n)) {
        if (startChar < 0) startChar = offset;
        endChar = offset + val.length;
      }
    }
    if (startChar < 0 || endChar <= startChar) return lemma;
    // If an overlapping highlight split the `<mark class="reader-vocab">`
    // element into fragments, expand to the full enclosing word token so
    // `startChar..endChar` still matches the stored `range:start:end`.
    const isWordChar = (ch) => /[A-Za-z'\u2019\-]/.test(ch);
    while (startChar > 0 && isWordChar(fullText[startChar - 1])) startChar -= 1;
    while (endChar < fullText.length && isWordChar(fullText[endChar])) endChar += 1;
    const quote = fullText.slice(startChar, endChar) || (mark.textContent || "");
    const ctx = vocabContextFor(startChar, endChar);
    return JSON.stringify({
      lemma,
      quote,
      startChar,
      endChar,
      contextText: ctx ? ctx.contextText : null,
      contextStart: ctx ? ctx.contextStart : null,
      contextEnd: ctx ? ctx.contextEnd : null,
    });
  }

  function findVocabMarkAt(target, clientX, clientY) {
    const rawEl = target && target.nodeType === 3 ? target.parentElement : target;
    if (rawEl && rawEl.closest) {
      const direct = rawEl.closest("mark." + VOCAB_MARK_CLASS);
      if (direct) return direct;
    }
    if (document.elementFromPoint && Number.isFinite(clientX) && Number.isFinite(clientY)) {
      const ptEl = document.elementFromPoint(clientX, clientY);
      const el = ptEl && ptEl.nodeType === 3 ? ptEl.parentElement : ptEl;
      if (el && el.closest) {
        const fromPt = el.closest("mark." + VOCAB_MARK_CLASS);
        if (fromPt) return fromPt;
      }
    }
    return null;
  }

  function buildVocabFormMap(lexicon) {
    const map = new Map();
    for (const item of lexicon || []) {
      if (!item || !item.lemma || !item.forms) continue;
      for (const form of item.forms) {
        const key = String(form).toLowerCase();
        // Longest-form-wins is unnecessary because tokens are exact matches.
        if (!map.has(key)) map.set(key, { lemma: item.lemma, depth: item.depth || 1 });
      }
    }
    return map;
  }

  function applyVocabMarksInternal(lexicon) {
    clearMarks(VOCAB_MARK_CLASS);
    pendingVocabLexicon = lexicon || [];
    if (!contentEl || pendingVocabLexicon.length === 0) return;

    const formMap = buildVocabFormMap(pendingVocabLexicon);
    if (formMap.size === 0) return;

    const nodes = collectTextNodes(contentEl);
    let text = "";
    const spans = [];
    for (const node of nodes) {
      const start = text.length;
      text += node.nodeValue;
      spans.push({ start, end: text.length, node });
    }

    // Collect hits first so the DOM is walked once, right to left.
    const hits = [];
    VOCAB_TOKEN_RE.lastIndex = 0;
    let m;
    while ((m = VOCAB_TOKEN_RE.exec(text)) !== null) {
      const entry = formMap.get(m[0].toLowerCase());
      if (entry) {
        hits.push({ start: m.index, end: m.index + m[0].length, lemma: entry.lemma, depth: entry.depth });
      }
    }
    if (hits.length === 0) return;

    wrapVocabHits(hits, spans);
    invalidatePageCharCache();
    invalidateTextOffsetCache();
  }

  // Wraps hits per text node. Working right-to-left per node keeps earlier
  // offsets valid while we split text.
  function wrapVocabHits(hits, spans) {
    const byNode = new Map();
    for (const hit of hits) {
      for (const span of spans) {
        if (span.end <= hit.start) continue;
        if (span.start >= hit.end) break;
        const sliceStart = Math.max(hit.start, span.start) - span.start;
        const sliceEnd = Math.min(hit.end, span.end) - span.start;
        if (sliceEnd <= sliceStart) continue;
        if (!byNode.has(span.node)) byNode.set(span.node, []);
        byNode.get(span.node).push({ start: sliceStart, end: sliceEnd, depth: hit.depth, lemma: hit.lemma });
      }
    }

    for (const [node, ranges] of byNode) {
      // Walk backwards so earlier offsets stay valid while we split.
      //
      // `current` is always the text node whose offset 0 corresponds to the
      // original node's offset `shift`. After wrapping a range we move to the
      // fragment *before* the <mark>, never into it — otherwise the next word
      // would nest inside the previous mark and lose its own underline.
      ranges.sort((a, b) => b.start - a.start);
      let current = node;
      let shift = 0;
      for (const range of ranges) {
        const s = range.start - shift;
        const e = range.end - shift;
        const len = current.nodeValue.length;
        if (s < 0 || s >= len) continue;
        const clampedEnd = Math.min(e, len);

        // Everything from `s` on remains in `current`; the tail after the match
        // is split off and left untouched in the DOM.
        if (s > 0) {
          current = current.splitText(s);
          shift += s;
        }
        const tail = clampedEnd - s < current.nodeValue.length
          ? current.splitText(clampedEnd - s)
          : null;

        const mark = document.createElement("mark");
        mark.className =
          VOCAB_MARK_CLASS + " vocab-d" + Math.max(1, Math.min(3, range.depth));
        mark.dataset.vocabLemma = range.lemma;
        current.parentNode.replaceChild(mark, current);
        mark.appendChild(current);

        // Continue with the text that precedes this mark. `shift` becomes that
        // fragment's offset within the original node.
        const before = mark.previousSibling;
        if (!before || before.nodeType !== Node.TEXT_NODE) break;
        current = before;
        shift = range.start - before.nodeValue.length;
        void tail;
      }
    }
    invalidateTextOffsetCache();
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
    invalidatePageCharCache();
    if (isCustomSelectionMode() && customSelActive) {
      renderCustomSelectionOverlay();
    }
  }

  function demoteTallUnfragmentable(maxHeightPx) {
    if (!contentEl || hasDemotedTall || (currentCfg && currentCfg.isTxt)) return;
    hasDemotedTall = true;
    const map = {
      "inline-block": "block",
      "inline-flex": "flex",
      "inline-grid": "grid",
      "inline-table": "table",
    };
    const candidates = contentEl.querySelectorAll(
      "div, section, article, aside, table, figure, blockquote, p[class], p[style], span[class], span[style]"
    );
    const toDemote = [];
    for (let i = 0; i < candidates.length; i++) {
      const el = candidates[i];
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
        toDemote.push([el, rep]);
      }
    }
    for (let i = 0; i < toDemote.length; i++) {
      toDemote[i][0].style.setProperty("display", toDemote[i][1], "important");
    }
  }

  function isCustomSelectionMode() {
    return Boolean(currentCfg && currentCfg.customSelection);
  }

  function invalidatePageCharCache() {
    pageCharCache = null;
  }

  function clearCustomLongPressTimer() {
    if (customLongPressTimer) {
      clearTimeout(customLongPressTimer);
      customLongPressTimer = null;
    }
  }

  function hideCustomSelectionOverlay() {
    if (selLayerEl) selLayerEl.style.display = "none";
    if (selRectsEl) selRectsEl.innerHTML = "";
    customRenderedRects = [];
    customStartHandleGeom = null;
    customEndHandleGeom = null;
  }

  function findEnclosingBlock(node) {
    let cur = node && node.nodeType === 3 ? node.parentElement : node;
    while (cur && cur !== contentEl) {
      if (
        cur.matches &&
        cur.matches("p, li, dd, dt, h1, h2, h3, h4, h5, h6, blockquote, pre, aside, figcaption, td, th, div.reader-leaf-div")
      ) {
        return cur;
      }
      if (
        cur.tagName === "DIV" &&
        cur.querySelector &&
        !cur.querySelector("p, div, h1, h2, h3, h4, h5, h6, ul, ol, blockquote, section, article")
      ) {
        return cur;
      }
      cur = cur.parentElement;
    }
    return contentEl;
  }

  function getVisibleContentBounds() {
    const isVertical = currentCfg && currentCfg.writingMode === "vertical-rl";
    const paginated = currentCfg && currentCfg.readingFlow === "paginated" && !isVertical;
    const vw = winWidthPx || window.innerWidth || 360;
    const vh = winHeightPx || window.innerHeight || 640;
    if (paginated) {
      const tolX = Math.min(4, Math.max(1, Math.floor((gapPx || 16) * 0.25)));
      return {
        paginated: true,
        visLeft: clipLeftPx - tolX,
        visRight: clipLeftPx + clipWidthPx + tolX,
        visTop: clipTopPx - 8,
        visBottom: clipTopPx + clipHeightPx + 12,
        colMidX: clipLeftPx + colWidthPx + gapPx * 0.5,
      };
    }
    return {
      paginated: false,
      visLeft: 0,
      visRight: vw,
      visTop: 0,
      visBottom: vh,
      colMidX: vw * 0.5,
    };
  }

  function safeCharStartInNode(str, idx) {
    if (idx > 0 && idx < str.length) {
      const code = str.charCodeAt(idx);
      const prev = str.charCodeAt(idx - 1);
      if (code >= 0xDC00 && code <= 0xDFFF && prev >= 0xD800 && prev <= 0xDBFF) {
        return idx - 1;
      }
    }
    return idx;
  }

  function safeCharEndInNode(str, idx) {
    const code = str.charCodeAt(idx);
    if (code >= 0xD800 && code <= 0xDBFF && idx + 1 < str.length) {
      const next = str.charCodeAt(idx + 1);
      if (next >= 0xDC00 && next <= 0xDFFF) return idx + 2;
    }
    return idx + 1;
  }

  function ensurePageCharCache() {
    if (!contentEl) return null;
    const key = pageIndex + ":" + currentContentTx + ":" + activeCols + ":" + winWidthPx + "x" + winHeightPx + ":" + (window.scrollY || 0);
    if (pageCharCache && pageCharCache.key === key) {
      return pageCharCache;
    }

    const bounds = getVisibleContentBounds();
    const nodes = collectTextNodes(contentEl);
    const fullNodes = [];
    let acc = 0;
    for (let i = 0; i < nodes.length; i++) {
      const n = nodes[i];
      const len = n.nodeValue.length;
      fullNodes.push({
        node: n,
        start: acc,
        end: acc + len,
        block: findEnclosingBlock(n),
      });
      acc += len;
    }

    const chars = [];
    const nr = document.createRange();
    const chRange = document.createRange();

    for (let i = 0; i < fullNodes.length; i++) {
      const item = fullNodes[i];
      const s = item.node.nodeValue;
      const len = s.length;
      if (len === 0) continue;

      nr.selectNodeContents(item.node);
      const nrRect = nr.getBoundingClientRect();
      if (!nrRect || (nrRect.width === 0 && nrRect.height === 0)) continue;

      if (bounds.paginated) {
        if (
          nrRect.right < bounds.visLeft ||
          nrRect.left > bounds.visRight ||
          nrRect.bottom < bounds.visTop ||
          nrRect.top > bounds.visBottom
        ) {
          continue;
        }
      } else {
        if (nrRect.bottom < 0 || nrRect.top > winHeightPx) {
          continue;
        }
      }

      const measureNodeChar = (k) => {
        const startIdx = safeCharStartInNode(s, k);
        const endIdx = safeCharEndInNode(s, startIdx);
        chRange.setStart(item.node, startIdx);
        chRange.setEnd(item.node, endIdx);
        return { rect: firstNonZeroRangeRect(chRange), startIdx, endIdx };
      };

      let visStart = 0;
      let visEnd = len;

      if (bounds.paginated && len > 32) {
        if (nrRect.left < bounds.visLeft) {
          let lo = 0;
          let hi = len;
          while (lo < hi) {
            const mid = (lo + hi) >> 1;
            let k = mid;
            if (k > 0 && k < hi && safeCharStartInNode(s, k) < k && k + 1 < hi) {
              k += 1;
            }
            let q = -1;
            let qRect = null;
            while (k < hi) {
              const m = measureNodeChar(k);
              if (m.rect) {
                q = Math.max(mid, m.startIdx);
                qRect = m.rect;
                break;
              }
              k = Math.max(k + 1, m.endIdx);
            }
            if (q < 0) {
              hi = mid;
            } else if (qRect.right < bounds.visLeft) {
              lo = Math.max(mid + 1, safeCharEndInNode(s, safeCharStartInNode(s, q)));
            } else {
              hi = q;
            }
          }
          visStart = safeCharStartInNode(s, Math.max(0, lo - 4));
        }

        if (nrRect.right > bounds.visRight && visStart < len) {
          let lo = visStart;
          let hi = len;
          while (lo < hi) {
            const mid = (lo + hi) >> 1;
            let k = mid;
            if (k > 0 && k < hi && safeCharStartInNode(s, k) < k && k + 1 < hi) {
              k += 1;
            }
            let q = -1;
            let qRect = null;
            while (k < hi) {
              const m = measureNodeChar(k);
              if (m.rect) {
                q = Math.max(mid, m.startIdx);
                qRect = m.rect;
                break;
              }
              k = Math.max(k + 1, m.endIdx);
            }
            if (q < 0) {
              hi = mid;
            } else if (qRect.left > bounds.visRight) {
              hi = q;
            } else {
              lo = Math.max(mid + 1, safeCharEndInNode(s, safeCharStartInNode(s, q)));
            }
          }
          visEnd = Math.min(len, safeCharEndInNode(s, Math.min(len - 1, lo + 4)));
        }
      }

      for (let idx = visStart; idx < visEnd; ) {
        const startIdx = safeCharStartInNode(s, idx);
        const endIdx = safeCharEndInNode(s, startIdx);
        idx = endIdx;
        chRange.setStart(item.node, startIdx);
        chRange.setEnd(item.node, endIdx);
        const cr = firstNonZeroRangeRect(chRange);
        if (!cr || cr.width <= 0 || cr.height <= 0) continue;

        if (bounds.paginated) {
          if (cr.right < bounds.visLeft || cr.left > bounds.visRight || cr.bottom < bounds.visTop || cr.top > bounds.visBottom) {
            continue;
          }
        } else {
          if (cr.bottom < 0 || cr.top > winHeightPx) {
            continue;
          }
        }

        const midX = (cr.left + cr.right) * 0.5;
        const col = activeCols === 2 && midX >= bounds.colMidX ? 1 : 0;
        chars.push({
          startChar: item.start + startIdx,
          endChar: item.start + endIdx,
          text: s.slice(startIdx, endIdx),
          left: cr.left,
          right: cr.right,
          top: cr.top,
          bottom: cr.bottom,
          midX: midX,
          midY: (cr.top + cr.bottom) * 0.5,
          col: col,
          block: item.block,
        });
      }
    }

    const lines = [];
    let curLine = null;
    for (let i = 0; i < chars.length; i++) {
      const c = chars[i];
      if (!curLine || c.col !== curLine.col) {
        curLine = {
          col: c.col,
          top: c.top,
          bottom: c.bottom,
          midY: c.midY,
          left: c.left,
          right: c.right,
          chars: [c],
        };
        lines.push(curLine);
        continue;
      }
      const lineH = Math.max(8, curLine.bottom - curLine.top);
      const cH = Math.max(8, c.bottom - c.top);
      const overlapY = Math.min(curLine.bottom, c.bottom) - Math.max(curLine.top, c.top);
      const wrappedDown = c.midY > curLine.midY + Math.max(6, lineH * 0.38) && c.left < curLine.right - 10;
      const sameLine =
        (overlapY > 0 || Math.abs(c.midY - curLine.midY) <= Math.max(6, Math.min(lineH, cH) * 0.45)) &&
        !wrappedDown;
      if (sameLine) {
        curLine.chars.push(c);
        curLine.top = Math.min(curLine.top, c.top);
        curLine.bottom = Math.max(curLine.bottom, c.bottom);
        curLine.left = Math.min(curLine.left, c.left);
        curLine.right = Math.max(curLine.right, c.right);
        curLine.midY = (curLine.top + curLine.bottom) * 0.5;
      } else {
        curLine = {
          col: c.col,
          top: c.top,
          bottom: c.bottom,
          midY: c.midY,
          left: c.left,
          right: c.right,
          chars: [c],
        };
        lines.push(curLine);
      }
    }

    const minChar = chars.length > 0 ? chars[0].startChar : 0;
    const maxChar = chars.length > 0 ? chars[chars.length - 1].endChar : 0;
    pageCharCache = {
      key: key,
      fullNodes: fullNodes,
      chars: chars,
      lines: lines,
      minChar: minChar,
      maxChar: maxChar,
      colMidX: bounds.colMidX,
    };
    return pageCharCache;
  }

  function findCharAtPoint(clientX, clientY, allowFar) {
    const cache = ensurePageCharCache();
    if (!cache || cache.lines.length === 0) return null;

    let targetLines = cache.lines;
    if (activeCols === 2) {
      const pointerCol = clientX >= cache.colMidX ? 1 : 0;
      const colLines = cache.lines.filter((l) => l.col === pointerCol);
      if (colLines.length > 0) {
        targetLines = colLines;
      }
    }

    let bestLine = null;
    let bestLineDist = Infinity;
    for (let i = 0; i < targetLines.length; i++) {
      const l = targetLines[i];
      if (clientY >= l.top - 4 && clientY <= l.bottom + 4) {
        const d = Math.abs(clientY - l.midY);
        if (d < bestLineDist) {
          bestLineDist = d;
          bestLine = l;
        }
      }
    }

    if (!bestLine) {
      let minVertGap = Infinity;
      for (let i = 0; i < targetLines.length; i++) {
        const l = targetLines[i];
        const gap = clientY < l.top ? l.top - clientY : clientY - l.bottom;
        if (gap < minVertGap) {
          minVertGap = gap;
          bestLine = l;
        }
      }
      if (!allowFar && (!bestLine || minVertGap > 18)) {
        return null;
      }
    }

    if (!bestLine || bestLine.chars.length === 0) return null;
    if (!allowFar) {
      if (clientX < bestLine.left - 18 || clientX > bestLine.right + 18) {
        return null;
      }
    }

    const lineChars = bestLine.chars;
    const firstC = lineChars[0];
    const lastC = lineChars[lineChars.length - 1];
    if (clientX <= firstC.left) {
      return {
        char: firstC,
        caret: firstC.startChar,
        inside: firstC.left - clientX <= 18,
      };
    }
    if (clientX >= lastC.right) {
      return {
        char: lastC,
        caret: lastC.endChar,
        inside: clientX - lastC.right <= 18,
      };
    }

    let bestChar = firstC;
    let bestCharDist = Infinity;
    for (let i = 0; i < lineChars.length; i++) {
      const c = lineChars[i];
      if (clientX >= c.left && clientX <= c.right) {
        bestChar = c;
        bestCharDist = 0;
        break;
      }
      const d = clientX < c.left ? c.left - clientX : clientX - c.right;
      if (d < bestCharDist) {
        bestCharDist = d;
        bestChar = c;
      }
    }

    const caret = clientX <= bestChar.midX ? bestChar.startChar : bestChar.endChar;
    return {
      char: bestChar,
      caret: caret,
      inside: allowFar || bestCharDist <= 18,
    };
  }

  function blockLocalToGlobal(blockNodes, localPos, isEnd) {
    let acc = 0;
    for (let i = 0; i < blockNodes.length; i++) {
      const bn = blockNodes[i];
      const len = bn.end - bn.start;
      if (isEnd ? localPos <= acc + len : localPos < acc + len) {
        return bn.start + Math.max(0, localPos - acc);
      }
      acc += len;
    }
    const last = blockNodes[blockNodes.length - 1];
    return last ? last.end : 0;
  }

  function clampRangeToVisiblePage(startChar, endChar, cache) {
    if (!cache || cache.chars.length === 0) return { start: startChar, end: endChar };
    let visStart = -1;
    let visEnd = -1;
    for (let i = 0; i < cache.chars.length; i++) {
      const c = cache.chars[i];
      if (c.endChar <= startChar || c.startChar >= endChar) continue;
      if (!/\S/.test(c.text)) continue;
      const cs = Math.max(startChar, c.startChar);
      const ce = Math.min(endChar, c.endChar);
      if (visStart < 0) visStart = cs;
      visEnd = ce;
    }
    if (visStart >= 0 && visEnd > visStart) {
      return { start: visStart, end: visEnd };
    }
    return null;
  }

  function expandCharToWord(charObj) {
    const cache = ensurePageCharCache();
    if (!cache || !charObj) return null;
    const charIdx = charObj.startChar;
    const targetBlock = charObj.block || contentEl;
    const blockNodes = cache.fullNodes.filter((n) => n.block === targetBlock);
    if (blockNodes.length === 0) {
      return /\S/.test(charObj.text) ? { start: charObj.startChar, end: charObj.endChar } : null;
    }

    let localTarget = -1;
    let acc = 0;
    const parts = [];
    for (let i = 0; i < blockNodes.length; i++) {
      const bn = blockNodes[i];
      const len = bn.end - bn.start;
      if (localTarget < 0 && charIdx >= bn.start && charIdx < bn.end) {
        localTarget = acc + (charIdx - bn.start);
      }
      parts.push(bn.node.nodeValue);
      acc += len;
    }
    if (localTarget < 0) {
      return /\S/.test(charObj.text) ? { start: charObj.startChar, end: charObj.endChar } : null;
    }

    const fullText = parts.join("");
    const winStart = Math.max(0, localTarget - 200);
    const winEnd = Math.min(fullText.length, localTarget + 200);
    const slice = fullText.slice(winStart, winEnd);
    const relTarget = localTarget - winStart;

    let segLocalStart = relTarget;
    let segLocalEnd = relTarget + (charObj.endChar - charObj.startChar);
    let foundSeg = false;

    if (typeof Intl !== "undefined" && typeof Intl.Segmenter === "function") {
      try {
        if (!cachedWordSegmenter) {
          cachedWordSegmenter = new Intl.Segmenter(undefined, { granularity: "word" });
        }
        const segs = Array.from(cachedWordSegmenter.segment(slice));
        let hitIdx = -1;
        for (let i = 0; i < segs.length; i++) {
          const seg = segs[i];
          const nextIdx = seg.index + seg.segment.length;
          if (relTarget >= seg.index && relTarget < nextIdx) {
            hitIdx = i;
            break;
          }
        }
        if (hitIdx >= 0) {
          let chosen = segs[hitIdx];
          if (!/\S/.test(chosen.segment)) {
            let alt = null;
            for (let d = 1; d <= 2 && !alt; d++) {
              if (hitIdx + d < segs.length && /\S/.test(segs[hitIdx + d].segment)) alt = segs[hitIdx + d];
              else if (hitIdx - d >= 0 && /\S/.test(segs[hitIdx - d].segment)) alt = segs[hitIdx - d];
            }
            if (alt) chosen = alt;
          }
          if (/\S/.test(chosen.segment)) {
            segLocalStart = chosen.index;
            segLocalEnd = chosen.index + chosen.segment.length;
            foundSeg = true;
          }
        }
      } catch (_) {}
    }

    if (!foundSeg) {
      const ch = slice[relTarget] || "";
      if (/[A-Za-z0-9_'\u00C0-\u024F]/.test(ch)) {
        let s = relTarget;
        let e = relTarget + 1;
        while (s > 0 && /[A-Za-z0-9_'\u00C0-\u024F]/.test(slice[s - 1])) s--;
        while (e < slice.length && /[A-Za-z0-9_'\u00C0-\u024F]/.test(slice[e])) e++;
        segLocalStart = s;
        segLocalEnd = e;
      } else if (!/\S/.test(ch)) {
        return null;
      }
    }

    const gStart = blockLocalToGlobal(blockNodes, winStart + segLocalStart, false);
    const gEnd = blockLocalToGlobal(blockNodes, winStart + segLocalEnd, true);
    return clampRangeToVisiblePage(gStart, gEnd, cache);
  }

  function extractCustomSelectionQuote(startChar, endChar) {
    const cache = ensurePageCharCache();
    if (!cache || endChar <= startChar) return "";
    const blocks = [];
    let curBlock = null;
    let curParts = [];
    let curInPre = false;

    const flushBlock = () => {
      if (curParts.length === 0) return;
      let joined = curParts.join("");
      if (!curInPre) {
        joined = joined.replace(/[\r\n\t]+/g, " ").replace(/ {2,}/g, " ");
      }
      if (joined.trim().length > 0) {
        blocks.push(joined.trim());
      }
      curParts = [];
    };

    for (let i = 0; i < cache.fullNodes.length; i++) {
      const item = cache.fullNodes[i];
      if (item.end <= startChar) continue;
      if (item.start >= endChar) break;
      const s = Math.max(0, startChar - item.start);
      const e = Math.min(item.node.nodeValue.length, endChar - item.start);
      if (e <= s) continue;
      const piece = item.node.nodeValue.slice(s, e);
      if (item.block === contentEl && !/\S/.test(piece)) continue;
      const inPre = Boolean(item.node.parentElement && item.node.parentElement.closest && item.node.parentElement.closest("pre, code"));
      if (curBlock !== null && item.block !== curBlock) {
        flushBlock();
      }
      curBlock = item.block;
      curInPre = curInPre || inPre;
      curParts.push(piece);
    }
    flushBlock();
    return blocks.join("\n").trim();
  }

  function getCustomSelectionAnchor() {
    const w = Math.max(1, winWidthPx || window.innerWidth);
    const h = Math.max(1, winHeightPx || window.innerHeight);
    if (!customRenderedRects || customRenderedRects.length === 0) {
      return { cx: 0.5, topY: 0.45, bottomY: 0.52 };
    }
    let minL = Infinity;
    let minT = Infinity;
    let maxR = -Infinity;
    let maxB = -Infinity;
    for (let i = 0; i < customRenderedRects.length; i++) {
      const r = customRenderedRects[i];
      if (r.left < minL) minL = r.left;
      if (r.top < minT) minT = r.top;
      if (r.right > maxR) maxR = r.right;
      if (r.bottom > maxB) maxB = r.bottom;
    }
    const cx = Math.max(0, Math.min(1, (minL + maxR) / 2 / w));
    const topY = Math.max(0, Math.min(1, minT / h));
    const bottomY = Math.max(topY, Math.min(1, maxB / h));
    return { cx, topY, bottomY };
  }

  function renderCustomSelectionOverlay() {
    ensureStage();
    if (!isCustomSelectionMode() || !customSelActive || customSelEnd <= customSelStart) {
      hideCustomSelectionOverlay();
      return false;
    }
    const cache = ensurePageCharCache();
    if (!cache || cache.lines.length === 0) {
      window.ReaderBridge.clearSelection();
      return false;
    }

    const lineGapSplit = Math.max(24, (Number(currentCfg && currentCfg.fontSizeSp) || 20) * 1.6);
    const mergedRects = [];
    for (let li = 0; li < cache.lines.length; li++) {
      const line = cache.lines[li];
      let curRect = null;
      for (let ci = 0; ci < line.chars.length; ci++) {
        const c = line.chars[ci];
        if (c.endChar <= customSelStart || c.startChar >= customSelEnd) continue;
        if (!curRect) {
          curRect = { left: c.left, right: c.right, top: c.top, bottom: c.bottom, col: line.col };
        } else if (c.left - curRect.right > lineGapSplit) {
          mergedRects.push(curRect);
          curRect = { left: c.left, right: c.right, top: c.top, bottom: c.bottom, col: line.col };
        } else {
          curRect.left = Math.min(curRect.left, c.left);
          curRect.right = Math.max(curRect.right, c.right);
          curRect.top = Math.min(curRect.top, c.top);
          curRect.bottom = Math.max(curRect.bottom, c.bottom);
        }
      }
      if (curRect) mergedRects.push(curRect);
    }

    if (mergedRects.length === 0) {
      window.ReaderBridge.clearSelection();
      return false;
    }

    customRenderedRects = mergedRects;
    const sr = stageEl ? stageEl.getBoundingClientRect() : { left: 0, top: 0 };

    if (selRectsEl) {
      selRectsEl.innerHTML = "";
      for (let i = 0; i < mergedRects.length; i++) {
        const r = mergedRects[i];
        const div = document.createElement("div");
        div.className = "reader-sel-rect";
        div.style.left = (r.left - sr.left) + "px";
        div.style.top = (r.top - sr.top) + "px";
        div.style.width = Math.max(2, r.right - r.left) + "px";
        div.style.height = Math.max(10, r.bottom - r.top) + "px";
        selRectsEl.appendChild(div);
      }
    }

    const firstR = mergedRects[0];
    const lastR = mergedRects[mergedRects.length - 1];
    customStartHandleGeom = {
      barX: firstR.left,
      top: firstR.top,
      bottom: firstR.bottom,
      col: firstR.col,
    };
    customEndHandleGeom = {
      barX: lastR.right,
      top: lastR.top,
      bottom: lastR.bottom,
      col: lastR.col,
    };

    if (selStartHandleEl) {
      selStartHandleEl.style.left = (firstR.left - sr.left) + "px";
      selStartHandleEl.style.top = (firstR.top - sr.top) + "px";
      selStartHandleEl.style.height = Math.max(10, firstR.bottom - firstR.top) + "px";
    }
    if (selEndHandleEl) {
      selEndHandleEl.style.left = (lastR.right - sr.left) + "px";
      selEndHandleEl.style.top = (lastR.top - sr.top) + "px";
      selEndHandleEl.style.height = Math.max(10, lastR.bottom - lastR.top) + "px";
    }
    if (selLayerEl) {
      selLayerEl.style.display = "block";
    }
    return true;
  }

  function isPointInsideCustomSelection(clientX, clientY, padPx) {
    const pad = padPx || 14;
    for (let i = 0; i < customRenderedRects.length; i++) {
      const r = customRenderedRects[i];
      if (
        clientX >= r.left - pad &&
        clientX <= r.right + pad &&
        clientY >= r.top - pad &&
        clientY <= r.bottom + pad
      ) {
        return true;
      }
    }
    return false;
  }

  function hitTestCustomHandles(clientX, clientY) {
    if (!customSelActive || !customStartHandleGeom || !customEndHandleGeom) return null;
    const sameSingleLine =
      customRenderedRects.length === 1 &&
      customStartHandleGeom.col === customEndHandleGeom.col;
    const spanW = sameSingleLine ? Math.max(0, customEndHandleGeom.barX - customStartHandleGeom.barX) : 999;
    const barHalf = sameSingleLine ? Math.min(14, Math.max(8, spanW * 0.25)) : 18;

    const candidates = [];
    const check = (which, g, knobY) => {
      const lineMidY = (g.top + g.bottom) * 0.5;
      const knobDist = Math.hypot(clientX - g.barX, clientY - knobY);
      const inKnob = knobDist <= 30;
      const clampedBarY = Math.max(g.top, Math.min(g.bottom, clientY));
      const barDist = Math.hypot(clientX - g.barX, clientY - clampedBarY);
      const inBar = Math.abs(clientX - g.barX) <= barHalf && clientY >= g.top - 10 && clientY <= g.bottom + 10;
      if (inKnob || inBar) {
        const offsetY = Math.max(-18, Math.min(18, lineMidY - clientY));
        candidates.push({ which, dist: inKnob ? knobDist : barDist + 6, offsetY });
      }
    };

    check("start", customStartHandleGeom, customStartHandleGeom.top - 4);
    check("end", customEndHandleGeom, customEndHandleGeom.bottom + 4);
    if (candidates.length === 0) return null;
    candidates.sort((a, b) => a.dist - b.dist);
    return { which: candidates[0].which, offsetY: candidates[0].offsetY };
  }

  function prevVisibleCharStart(pos, cache) {
    if (!cache || cache.chars.length === 0) return Math.max(0, pos - 1);
    for (let i = cache.chars.length - 1; i >= 0; i--) {
      if (cache.chars[i].startChar < pos) return cache.chars[i].startChar;
    }
    return cache.chars[0].startChar;
  }

  function nextVisibleCharEnd(pos, cache) {
    if (!cache || cache.chars.length === 0) return pos + 1;
    for (let i = 0; i < cache.chars.length; i++) {
      if (cache.chars[i].endChar > pos) return cache.chars[i].endChar;
    }
    return cache.chars[cache.chars.length - 1].endChar;
  }

  function updateCustomDragSelection(clientX, clientY) {
    if (!customDragHandle) return;
    const cache = ensurePageCharCache();
    if (!cache || cache.chars.length === 0) return;

    const queryY = customDragHandle === "longpress" ? clientY : (clientY + customDragOffsetY);
    const hit = findCharAtPoint(clientX, queryY, true);
    if (!hit) return;

    let nextStart = customSelStart;
    let nextEnd = customSelEnd;

    if (customDragHandle === "longpress") {
      if (hit.char.endChar <= customDragAnchorStart) {
        nextStart = hit.char.startChar;
        nextEnd = customDragAnchorEnd;
      } else if (hit.char.startChar >= customDragAnchorStart) {
        nextStart = customDragAnchorStart;
        nextEnd = Math.max(customDragAnchorEnd, hit.char.endChar);
      } else {
        nextStart = customDragAnchorStart;
        nextEnd = customDragAnchorEnd;
      }
    } else if (customDragHandle === "start") {
      const anchor = customSelEnd;
      if (hit.char.startChar >= anchor || (hit.caret > anchor && hit.char.endChar > anchor)) {
        customDragHandle = "end";
        nextStart = anchor;
        nextEnd = Math.max(nextVisibleCharEnd(anchor, cache), hit.char.endChar);
      } else {
        nextStart = Math.min(hit.caret, prevVisibleCharStart(anchor, cache));
        nextEnd = anchor;
      }
    } else if (customDragHandle === "end") {
      const anchor = customSelStart;
      if (hit.char.endChar <= anchor || (hit.caret < anchor && hit.char.startChar < anchor)) {
        customDragHandle = "start";
        nextStart = Math.min(prevVisibleCharStart(anchor, cache), hit.char.startChar);
        nextEnd = anchor;
      } else {
        nextStart = anchor;
        nextEnd = Math.max(hit.caret, nextVisibleCharEnd(anchor, cache));
      }
    }

    if (nextEnd <= nextStart) return;
    if (nextStart !== customSelStart || nextEnd !== customSelEnd) {
      customSelStart = nextStart;
      customSelEnd = nextEnd;
      renderCustomSelectionOverlay();
    }
  }

  function hasNonEmptySelection() {
    if (isCustomSelectionMode()) {
      return customSelActive && customSelEnd > customSelStart;
    }
    const sel = window.getSelection();
    return !!(sel && !sel.isCollapsed && sel.rangeCount > 0 && sel.toString().trim().length > 0);
  }

  function getSelectionSignature(sel) {
    if (!sel || sel.isCollapsed || sel.rangeCount === 0) return "";
    const text = sel.toString();
    const r = sel.getRangeAt(0);
    return r.startOffset + ":" + r.endOffset + ":" + text.length + ":" + text.slice(0, 12) + ":" + text.slice(-12);
  }

  function getSelectionAnchor(sel) {
    const rect = sel.getRangeAt(0).getBoundingClientRect();
    const w = Math.max(1, winWidthPx || window.innerWidth);
    const h = Math.max(1, winHeightPx || window.innerHeight);
    if (rect.width === 0 && rect.height === 0) {
      return { cx: 0.5, topY: 0.45, bottomY: 0.52 };
    }
    const cx = Math.max(0, Math.min(1, (rect.left + rect.right) / 2 / w));
    const topY = Math.max(0, Math.min(1, rect.top / h));
    const bottomY = Math.max(topY, Math.min(1, rect.bottom / h));
    return { cx, topY, bottomY };
  }

  function isPointInsideRange(range, clientX, clientY, padPx) {
    if (!range) return false;
    const pad = padPx || 14;
    const rects = range.getClientRects();
    for (let i = 0; i < rects.length; i++) {
      const r = rects[i];
      if (r.width === 0 && r.height === 0) continue;
      if (
        clientX >= r.left - pad &&
        clientX <= r.right + pad &&
        clientY >= r.top - pad &&
        clientY <= r.bottom + pad
      ) {
        return true;
      }
    }
    const b = range.getBoundingClientRect();
    return (
      b.width > 0 &&
      b.height > 0 &&
      clientX >= b.left - pad &&
      clientX <= b.right + pad &&
      clientY >= b.top - pad &&
      clientY <= b.bottom + pad
    );
  }

  function isPointInsideSelection(clientX, clientY, padPx) {
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || sel.rangeCount === 0) return false;
    return isPointInsideRange(sel.getRangeAt(0), clientX, clientY, padPx);
  }

  function triggerSelectionRetap(retapRange) {
    if (!hasNonEmptySelection() && retapRange) {
      try {
        const s = window.getSelection();
        if (s) {
          s.removeAllRanges();
          s.addRange(retapRange);
        }
      } catch (_) {}
    }
    if (!hasNonEmptySelection()) return false;
    try {
      const s = window.getSelection();
      lastRetapRange = s && s.rangeCount > 0 ? s.getRangeAt(0).cloneRange() : retapRange;
      lastActiveSelectionRange = lastRetapRange;
    } catch (_) {
      lastRetapRange = retapRange;
    }
    lastRetapSelectionMs = Date.now();
    requestSelectionMenu();
    return true;
  }

  function requestSelectionMenu() {
    if (isCustomSelectionMode()) {
      if (!hasNonEmptySelection()) return;
      const anchor = getCustomSelectionAnchor();
      callNative("onSelectionMenuRequested", anchor.cx, anchor.topY, anchor.bottomY);
      return;
    }
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || sel.rangeCount === 0 || !sel.toString().trim()) {
      return;
    }
    const anchor = getSelectionAnchor(sel);
    callNative("onSelectionMenuRequested", anchor.cx, anchor.topY, anchor.bottomY);
  }

  function scheduleSelectionMenu() {
    if (selectionMenuTimer) clearTimeout(selectionMenuTimer);
    selectionMenuTimer = setTimeout(() => {
      selectionMenuTimer = null;
      if (hasNonEmptySelection()) {
        requestSelectionMenu();
      }
    }, 140);
  }

  function notifySelectionState() {
    if (isCustomSelectionMode()) {
      if (!hasNonEmptySelection()) {
        callNative("onSelectionChanged", false, 0.5, 0.0, 0.0);
        return;
      }
      const anchor = getCustomSelectionAnchor();
      callNative("onSelectionChanged", true, anchor.cx, anchor.topY, anchor.bottomY);
      return;
    }
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || sel.rangeCount === 0 || !sel.toString().trim()) {
      lastActiveSelectionRange = null;
      callNative("onSelectionChanged", false, 0.5, 0.0, 0.0);
      return;
    }
    try {
      lastActiveSelectionRange = sel.getRangeAt(0).cloneRange();
    } catch (_) {}
    const anchor = getSelectionAnchor(sel);
    callNative("onSelectionChanged", true, anchor.cx, anchor.topY, anchor.bottomY);
  }

  function hideScrollHint() {
    scrollPullDir = 0;
    scrollPullAmount = 0;
    scrollPullStartY = null;
    if (scrollHintEl) {
      scrollHintEl.style.opacity = "0";
      scrollHintEl.style.display = "none";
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

  function readCurrentVisualTx() {
    if (trackEl && typeof window.getComputedStyle === "function") {
      try {
        const tf = window.getComputedStyle(trackEl).transform;
        if (tf && tf !== "none") {
          if (typeof DOMMatrix !== "undefined") {
            const m = new DOMMatrix(tf);
            if (Number.isFinite(m.m41)) return m.m41;
          } else {
            const m3d = tf.match(/^matrix3d\(([^)]+)\)$/);
            if (m3d) {
              const v = parseFloat(m3d[1].split(",")[12]);
              if (Number.isFinite(v)) return v;
            }
            const m2d = tf.match(/^matrix\(([^)]+)\)$/);
            if (m2d) {
              const v = parseFloat(m2d[1].split(",")[4]);
              if (Number.isFinite(v)) return v;
            }
          }
        }
      } catch (_) {}
    }
    return currentContentTx;
  }

  function freezeOngoingAnimationForTouch() {
    if (!isAnimationRunning()) return false;
    const liveTx = readCurrentVisualTx();
    if (animRafId !== null) {
      cancelAnimationFrame(animRafId);
      animRafId = null;
    }
    if (animWatchdogId !== null) {
      clearTimeout(animWatchdogId);
      animWatchdogId = null;
    }
    activeAnimFinalize = null;
    setContentTx(liveTx, false);
    clearActiveWaapiAnimations();
    return true;
  }

  function clearActiveWaapiAnimations() {
    if (activeTrackAnim) {
      const tAnim = activeTrackAnim;
      activeTrackAnim = null;
      try {
        tAnim.onfinish = null;
        tAnim.oncancel = null;
        tAnim.cancel();
      } catch (_) {}
    }
    if (activeSpineAnim) {
      const sAnim = activeSpineAnim;
      activeSpineAnim = null;
      try {
        sAnim.onfinish = null;
        sAnim.oncancel = null;
        sAnim.cancel();
      } catch (_) {}
    }
  }

  function cancelOngoingAnimation(interrupted) {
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
      fin(Boolean(interrupted));
    } else {
      clearActiveWaapiAnimations();
    }
  }

  // Smooth release curve for page-turn settle. The previous
  // cubic-bezier(0.16, 1, 0.3, 1) moved most of the remaining distance in the
  // first frame, which read as a jump/stutter after lifting a finger (and made
  // WebView rasterize a huge new strip in one frame).
  const PAGE_TURN_SETTLE_EASING = "cubic-bezier(0.25, 0.1, 0.25, 1)";

  function animateContentTo(fromTx, toTx, durationMs, onDone) {
    const startTx = fromTx;
    const endTx = Math.round(toTx);
    if (Math.abs(endTx - startTx) <= 1 || durationMs <= 0) {
      clearActiveWaapiAnimations();
      setContentTx(endTx, true);
      onDone(false);
      if (pendingRelayout && !isPointerDown && currentCfg) {
        pendingRelayout = false;
        recalcLayout(true, false);
      }
      return;
    }
    const duration = Math.max(80, durationMs);
    let startTs = null;

    activeAnimFinalize = (wasInterrupted) => {
      if (animWatchdogId !== null) {
        clearTimeout(animWatchdogId);
        animWatchdogId = null;
      }
      // Write final inline transform BEFORE cancelling forwards-filling animations to avoid a 1-frame flash.
      setContentTx(endTx, true);
      clearActiveWaapiAnimations();
      onDone(Boolean(wasInterrupted));
      if (pendingRelayout && !isPointerDown && currentCfg) {
        pendingRelayout = false;
        recalcLayout(true, false);
      }
    };

    animWatchdogId = setTimeout(() => {
      if (activeAnimFinalize) {
        cancelOngoingAnimation(false);
      }
    }, duration + 160);

    if (trackEl && typeof trackEl.animate === "function") {
      try {
        setContentTx(startTx, false);
        const fromPx = Number(startTx.toFixed(2));
        const anim = trackEl.animate(
          [
            { transform: "translate3d(" + fromPx + "px, 0, 0)" },
            { transform: "translate3d(" + endTx + "px, 0, 0)" },
          ],
          {
            duration,
            easing: PAGE_TURN_SETTLE_EASING,
            fill: "forwards",
          }
        );
        activeTrackAnim = anim;
        if (spineEl && activeCols === 2 && stridePx > 0) {
          const endBase = Math.round(-endTx / stridePx);
          const fromSpine = Number((startTx + endBase * stridePx).toFixed(2));
          const endSpine = Math.round(endTx + endBase * stridePx);
          activeSpineAnim = spineEl.animate(
            [
              { transform: "translate3d(" + fromSpine + "px, 0, 0)" },
              { transform: "translate3d(" + endSpine + "px, 0, 0)" },
            ],
            {
              duration,
              easing: PAGE_TURN_SETTLE_EASING,
              fill: "forwards",
            }
          );
        }
        anim.onfinish = () => {
          if (activeTrackAnim !== anim) return;
          const fin = activeAnimFinalize;
          activeAnimFinalize = null;
          if (fin) fin(false);
        };
        return;
      } catch (_) {
        clearActiveWaapiAnimations();
      }
    }

    const tick = (now) => {
      if (startTs === null) startTs = now;
      const t = Math.max(0, Math.min(1, (now - startTs) / duration));
      const eased = 1 - Math.pow(1 - t, 2);
      setContentTx(startTx + (endTx - startTx) * eased, false);
      if (t < 1) {
        animRafId = requestAnimationFrame(tick);
      } else {
        animRafId = null;
        const fin = activeAnimFinalize;
        activeAnimFinalize = null;
        if (fin) fin(false);
      }
    };
    animRafId = requestAnimationFrame(tick);
  }

  function recalcLayout(preserveOffset, silent, fromResize) {
    if (!currentCfg || !clipEl || !contentEl) return;
    invalidatePageCharCache();
    cancelOngoingAnimation();
    hideScrollHint();
    let anchor = -1;
    let restoreLocator = "";
    if (preserveOffset) {
      if (pinnedRestoreAnchor) {
        restoreLocator = pinnedRestoreAnchor;
      } else if (fromResize) {
        if (resizeAnchor < 0) {
          resizeAnchor = currentAnchorOffset();
        }
        anchor = resizeAnchor;
      } else {
        resizeAnchor = -1;
        anchor = currentAnchorOffset();
      }
    } else {
      resizeAnchor = -1;
    }
    const { winW, winH } = measureViewport();
    winWidthPx = winW;
    winHeightPx = winH;

    const fontSizePx = Math.max(12, Math.round(currentCfg.fontSizeSp || 20));
    const lineHeightPx = Math.max(fontSizePx + 4, Math.round(fontSizePx * (currentCfg.lineHeight || 1.55)));
    const paraSpacingPx = Math.max(0, Math.round(fontSizePx * (currentCfg.paragraphSpacingEm ?? 0.6)));
    document.documentElement.style.setProperty("--reader-font-size", fontSizePx + "px");
    document.documentElement.style.setProperty("--reader-line-height", lineHeightPx + "px");
    document.documentElement.style.setProperty("--reader-para-spacing", paraSpacingPx + "px");

    const mTop = Math.max(0, Math.round(currentCfg.marginTopDp ?? 12));
    const mBottom = Math.max(0, Math.round(currentCfg.marginBottomDp ?? 12));
    const mLeftBase = Math.max(8, Math.round(currentCfg.marginLeftDp ?? 18));
    const mRightBase = Math.max(8, Math.round(currentCfg.marginRightDp ?? 18));
    const hingeGap = Math.max(0, Math.round(currentCfg.hingeGapDp || 0));
    const isVertical = currentCfg.writingMode === "vertical-rl";
    const paginated = currentCfg.readingFlow === "paginated" && !isVertical;

    if (paginated) {
      activeCols = currentCfg.effectiveColumns === 2 ? 2 : 1;
      const rawAvailW = Math.max(160, winW - mLeftBase - mRightBase);
      const minSafeSpreadGap = activeCols === 2
        ? Math.ceil((mLeftBase + mRightBase + 1) / 2)
        : 0;
      const baseGap = Math.max(20, Math.round(currentCfg.columnGapDp || 40), hingeGap, minSafeSpreadGap);
      const targetMaxW = rawAvailW;

      let exactClipW;
      if (activeCols === 1) {
        colWidthPx = Math.floor(targetMaxW);
        exactClipW = colWidthPx;
        gapPx = Math.max(16, winW - exactClipW);
      } else {
        gapPx = Math.min(baseGap, Math.floor(rawAvailW * 0.35));
        colWidthPx = Math.max(100, Math.floor((targetMaxW - gapPx) / 2));
        exactClipW = colWidthPx * 2 + gapPx;
      }

      const leftPx = Math.max(0, Math.floor((winW - exactClipW) / 2));
      const rightPx = Math.max(0, winW - exactClipW - leftPx);

      const rawClipH = Math.max(120, winH - mTop - mBottom);
      const bottomGuard = Math.min(Math.max(8, Math.ceil(fontSizePx * 0.35)), Math.floor(rawClipH * 0.10));
      const exactClipH = Math.max(120, rawClipH - bottomGuard);
      const topPx = mTop;

      clipLeftPx = leftPx;
      clipTopPx = topPx;
      clipWidthPx = exactClipW;
      clipHeightPx = exactClipH;

      window.scrollTo(0, 0);
      if (stageEl) {
        stageEl.scrollLeft = 0;
        stageEl.scrollTop = 0;
      }
      clipEl.scrollLeft = 0;
      clipEl.scrollTop = 0;

      const useFullBleedClip = activeCols === 1 || gapPx >= Math.max(leftPx, rightPx);
      const topExtra = Math.min(2, topPx);
      const bottomExtra = Math.max(
        0,
        Math.min(winH - topPx - exactClipH, Math.max(4, Math.ceil(fontSizePx * 0.25)))
      );
      const clipBandTop = topPx - topExtra;
      const clipBandH = Math.min(winH - clipBandTop, exactClipH + topExtra + bottomExtra);
      const clipElLeft = useFullBleedClip ? 0 : leftPx;
      const clipElWidth = useFullBleedClip ? winW : exactClipW;
      contentLeftPx = useFullBleedClip ? leftPx : 0;
      clipEl.style.setProperty("position", "absolute", "important");
      clipEl.style.setProperty("top", clipBandTop + "px", "important");
      clipEl.style.setProperty("height", clipBandH + "px", "important");
      clipEl.style.setProperty("left", clipElLeft + "px", "important");
      clipEl.style.setProperty("width", clipElWidth + "px", "important");
      clipEl.style.removeProperty("right");
      clipEl.style.removeProperty("bottom");

      maxClipScrollLeft = 0;
      clipEl.scrollLeft = 0;
      if (trackEl) {
        trackEl.style.setProperty("width", clipElWidth + "px", "important");
        trackEl.style.setProperty("height", clipBandH + "px", "important");
      }

      contentEl.style.transform = "";
      contentEl.style.setProperty("margin", "0", "important");
      contentEl.style.setProperty("left", contentLeftPx + "px", "important");
      contentEl.style.setProperty("top", topExtra + "px", "important");
      contentEl.style.setProperty("width", exactClipW + "px", "important");
      contentEl.style.setProperty("height", exactClipH + "px", "important");
      contentEl.style.setProperty("padding", "0", "important");
      contentEl.style.setProperty("max-width", "none", "important");
      const colCountVal = activeCols === 2 ? "2" : "auto";
      contentEl.style.columnCount = colCountVal;
      contentEl.style.webkitColumnCount = colCountVal;
      contentEl.style.columnWidth = colWidthPx + "px";
      contentEl.style.webkitColumnWidth = colWidthPx + "px";
      contentEl.style.columnGap = gapPx + "px";
      contentEl.style.webkitColumnGap = gapPx + "px";
      setContentTx(0, true);

      document.documentElement.style.setProperty("--reader-col-width", colWidthPx + "px");
      document.documentElement.style.setProperty("--reader-col-height", Math.max(80, exactClipH - 8) + "px");

      if (hasMediaInContent && !imagesClassifiedOnce) {
        classifyImages();
        imagesClassifiedOnce = true;
      }
      demoteTallUnfragmentable(exactClipH);

      const nominalColStride = colWidthPx + gapPx;
      const totalCols = Math.max(
        activeCols,
        Math.round((contentEl.scrollWidth + gapPx) / nominalColStride)
      );
      stridePx = activeCols === 1 ? nominalColStride : (exactClipW + gapPx);
      pageTotal = Math.max(1, Math.ceil(totalCols / activeCols));

      const fullContentW = Math.max(
        exactClipW,
        totalCols * colWidthPx + Math.max(0, totalCols - 1) * gapPx
      );
      const trackW = Math.max(clipElWidth, (pageTotal - 1) * stridePx + clipElWidth);
      maxClipScrollLeft = Math.max(0, trackW - clipElWidth);
      if (trackEl) {
        trackEl.style.setProperty("width", trackW + "px", "important");
      }
      if (totalCols > activeCols) {
        contentEl.style.columnCount = String(totalCols);
        contentEl.style.webkitColumnCount = String(totalCols);
        contentEl.style.setProperty("width", fullContentW + "px", "important");
      }

      if (spineClipEl) {
        if (activeCols === 2) {
          spineClipEl.style.display = "block";
          spineClipEl.style.left = clipElLeft + "px";
          spineClipEl.style.top = clipBandTop + "px";
          spineClipEl.style.width = clipElWidth + "px";
          spineClipEl.style.height = clipBandH + "px";
        } else {
          spineClipEl.style.display = "none";
        }
      }
      if (spineEl) {
        if (activeCols === 2) {
          const halfW = Math.floor(exactClipW / 2);
          spineEl.style.display = "block";
          spineEl.style.left = (contentLeftPx - stridePx) + "px";
          spineEl.style.top = (topPx - clipBandTop) + "px";
          spineEl.style.width = (stridePx * 3) + "px";
          spineEl.style.height = exactClipH + "px";
          spineEl.style.backgroundImage =
            "linear-gradient(to right, transparent " + halfW + "px, var(--reader-fg) " + halfW + "px, var(--reader-fg) " + (halfW + 1) + "px, transparent " + (halfW + 1) + "px)";
          spineEl.style.backgroundSize = stridePx + "px 100%";
          spineEl.style.backgroundRepeat = "repeat-x";
          updateSpineTransform(currentContentTx, true);
        } else {
          spineEl.style.display = "none";
          spineEl.style.transform = "";
        }
      }
      lastRelayoutMetricsKey = winW + "x" + winH + ":" + contentEl.scrollWidth + ":" + fontSizePx;
      lastRelayoutLoadedFontCount = countLoadedFonts();

      if (pinnedToLast) {
        pageIndex = Math.max(0, pageTotal - 1);
      } else if (restoreLocator) {
        const resolved = resolvePaginatedPageForLocator(restoreLocator);
        if (resolved >= 0) {
          pageIndex = resolved;
        } else {
          pageIndex = Math.max(0, Math.min(pageIndex, pageTotal - 1));
        }
      } else if (anchor > 0) {
        const range = rangeForCharOffsets(anchor, anchor + 1);
        const rect = firstNonZeroRangeRect(range);
        if (rect) {
          const clipRect = clipEl.getBoundingClientRect();
          const originX = clipRect.left + contentLeftPx;
          const relX = rect.left - originX;
          pageIndex = pageIndexForOffset(relX);
        }
      } else {
        pageIndex = Math.max(0, Math.min(pageIndex, pageTotal - 1));
      }
      applyPageTransform(silent);
    } else {
      activeCols = 1;
      contentLeftPx = 0;
      maxClipScrollLeft = 0;
      clipEl.scrollLeft = 0;
      if (trackEl) {
        trackEl.style.transform = "";
        trackEl.style.removeProperty("width");
        trackEl.style.removeProperty("height");
      }
      if (spineClipEl) {
        spineClipEl.style.display = "none";
      }
      if (spineEl) {
        spineEl.style.display = "none";
      }
      clipEl.style.setProperty("position", "relative", "important");
      clipEl.style.removeProperty("top");
      clipEl.style.removeProperty("bottom");
      clipEl.style.removeProperty("left");
      clipEl.style.removeProperty("right");
      clipEl.style.removeProperty("width");
      clipEl.style.removeProperty("height");
      contentEl.style.setProperty("margin", "0 auto", "important");
      contentEl.style.removeProperty("left");
      contentEl.style.removeProperty("top");
      contentEl.style.removeProperty("width");
      contentEl.style.removeProperty("height");
      contentEl.style.columnCount = "auto";
      contentEl.style.webkitColumnCount = "auto";
      contentEl.style.columnWidth = "auto";
      contentEl.style.webkitColumnWidth = "auto";
      contentEl.style.columnGap = "normal";
      contentEl.style.transform = "";
      currentContentTx = 0;
      contentEl.style.setProperty("max-width", "none", "important");
      contentEl.style.setProperty("padding", mTop + "px " + mRightBase + "px " + mBottom + "px " + mLeftBase + "px", "important");
      document.documentElement.style.setProperty("--reader-col-width", Math.max(200, winW - mLeftBase - mRightBase) + "px");
      document.documentElement.style.setProperty("--reader-col-height", Math.max(160, winH - mTop - mBottom) + "px");
      if (hasMediaInContent && !imagesClassifiedOnce) {
        classifyImages();
        imagesClassifiedOnce = true;
      }
      pageTotal = Math.max(1, Math.ceil((isVertical ? document.documentElement.scrollWidth : document.documentElement.scrollHeight) / winH));
      lastRelayoutMetricsKey = winW + "x" + winH + ":" + document.documentElement.scrollHeight + ":" + fontSizePx;
      lastRelayoutLoadedFontCount = countLoadedFonts();
      if (restoreLocator) {
        applyRestoreLocatorScrolled(restoreLocator);
      }
      invalidatePageCharCache();
      if (isCustomSelectionMode() && customSelActive) {
        renderCustomSelectionOverlay();
      }
      if (!silent) notifyPosition();
    }
  }

  function applyPageTransform(silent) {
    if (!contentEl) return;
    if (stageEl && stageEl.scrollLeft !== 0) stageEl.scrollLeft = 0;
    if ((window.scrollX || 0) !== 0 || (window.scrollY || 0) !== 0) {
      window.scrollTo(0, 0);
    }
    pageIndex = Math.max(0, Math.min(pageTotal - 1, pageIndex));
    notifyPageHint();
    setContentTx(-Math.round(pageIndex * stridePx), true);
    invalidatePageCharCache();
    if (isCustomSelectionMode() && customSelActive) {
      renderCustomSelectionOverlay();
    }
    if (!silent) notifyPosition();
  }

  function turnPaginatedPage(dir) {
    clearMarks("reader-search-hit");
    if (isCustomSelectionMode() && customSelActive) {
      window.ReaderBridge.clearSelection();
    }
    pinnedToLast = false;
    pinnedRestoreAnchor = "";
    resizeAnchor = -1;
    const animDur = winWidthPx >= 760 ? 250 : 210;
    const targetPage = pageIndex + dir;
    if (targetPage < 0 || targetPage >= pageTotal) {
      cancelOngoingAnimation(true);
      const canCross = dir < 0
        ? (!currentCfg || currentCfg.hasPrevChapter !== false)
        : (!currentCfg || currentCfg.hasNextChapter !== false);
      if (canCross && currentCfg && currentCfg.nativeChapterPager) {
        triggerChapterBoundary(dir);
      } else if (canCross && effectiveAnim() === "push") {
        const fromTx = currentContentTx;
        const toTx = -Math.round(targetPage * stridePx);
        animateContentTo(fromTx, toTx, animDur, () => {
          triggerChapterBoundary(dir);
        });
      } else {
        triggerChapterBoundary(dir);
      }
      return;
    }

    if (effectiveAnim() === "none") {
      cancelOngoingAnimation(true);
      pageIndex = targetPage;
      applyPageTransform(false);
      return;
    }

    freezeOngoingAnimationForTouch();
    const fromTx = currentContentTx;
    const toTx = -Math.round(targetPage * stridePx);
    pageIndex = targetPage;
    notifyPageHint();
    pendingPositionNotify = true;
    animateContentTo(fromTx, toTx, animDur, (wasInterrupted) => {
      applyPageTransform(Boolean(wasInterrupted));
    });
  }

  function isTtsMarkVisibleInViewport() {
    if (!contentEl) return false;
    const marks = contentEl.querySelectorAll("mark.reader-tts-active");
    if (!marks || marks.length === 0) return false;
    const vw = window.innerWidth || document.documentElement.clientWidth || 0;
    const vh = window.innerHeight || document.documentElement.clientHeight || 0;
    let visLeft = 2;
    let visTop = 2;
    let visRight = vw - 2;
    let visBottom = vh - 2;
    if (clipEl) {
      const cr = clipEl.getBoundingClientRect();
      if (cr && cr.width > 0 && cr.height > 0) {
        visLeft = Math.max(visLeft, cr.left + 2);
        visTop = Math.max(visTop, cr.top + 2);
        visRight = Math.min(visRight, cr.right - 2);
        visBottom = Math.min(visBottom, cr.bottom - 2);
      }
    }
    if (visRight <= visLeft || visBottom <= visTop) return false;
    for (let i = 0; i < marks.length; i++) {
      const rects = marks[i].getClientRects ? marks[i].getClientRects() : null;
      if (rects && rects.length > 0) {
        for (let j = 0; j < rects.length; j++) {
          const r = rects[j];
          if (r.width <= 0 || r.height <= 0) continue;
          if (r.right > visLeft && r.left < visRight && r.bottom > visTop && r.top < visBottom) {
            return true;
          }
        }
      } else {
        const r = marks[i].getBoundingClientRect();
        if (r && r.width > 0 && r.height > 0 && r.right > visLeft && r.left < visRight && r.bottom > visTop && r.top < visBottom) {
          return true;
        }
      }
    }
    return false;
  }

  function notifyPosition() {
    pendingPositionNotify = false;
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
    const charOffset = currentAnchorOffset(pageIndex);
    const locator = charOffset >= 0 ? "char:" + charOffset : "frac:" + frac.toFixed(6);
    callNative("onPositionChanged", cur, tot, frac, locator);
    if (!isPointerDown && !isAnimationRunning() && isTtsMarkVisibleInViewport()) {
      callNative("onTtsMarkVisible");
    }
  }

  function applySettingsInternal(configJson, preserveOffset, silent) {
    ensureStage();
    if (typeof configJson === "string") {
      lastAppliedConfigStr = configJson;
    }
    const cfg = typeof configJson === "string" ? JSON.parse(configJson) : configJson;
    currentCfg = cfg;
    enhanceStageContentOnce(!!cfg.isTxt);

    const root = document.documentElement.style;
    root.setProperty("--reader-bg", cfg.bgHex || "#F6EFE1");
    root.setProperty("--reader-fg", cfg.fgHex || "#3A2E21");
    root.setProperty("--reader-accent", cfg.fgHex || "#1F1F1F");

    injectBuiltinFont(cfg.customFontId ? "" : cfg.fontFamily);
    injectCustomFont(cfg.customFontId, cfg.customFontFamily);
    const primaryFamily = cfg.customFontFamily
      ? "'" + cfg.customFontFamily + "', "
      : "";
    const fallbackFamily = cfg.fontFamily === "lxgw-wenkai"
      ? "'LXGWWenKai', 'Songti SC', 'Noto Serif CJK SC', Georgia, serif"
      : cfg.fontFamily === "sans-serif"
        ? "-apple-system, 'PingFang SC', 'Noto Sans CJK SC', system-ui, sans-serif"
        : cfg.fontFamily === "monospace"
          ? "ui-monospace, 'SF Mono', 'PingFang SC', 'Noto Sans Mono CJK SC', monospace"
          : "Georgia, 'Songti SC', 'Noto Serif CJK SC', serif";
    root.setProperty("--reader-font-family", primaryFamily + fallbackFamily);

    const weightNum = Number(cfg.fontWeight) || 500;
    const isSingleWeightFont = !!cfg.customFontId || cfg.fontFamily === "lxgw-wenkai";
    root.setProperty("--reader-font-weight", String(weightNum));
    let strokeVal = "0px transparent";
    if (isSingleWeightFont) {
      if (weightNum >= 700) {
        strokeVal = "0.024em currentColor";
      } else if (weightNum >= 500 && weightNum < 600) {
        strokeVal = "0.018em currentColor";
      }
    }
    root.setProperty("--reader-text-stroke", strokeVal);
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
          "url('" + READER_ORIGIN + "/assets/texture/" + encodeURIComponent(texId) + "')";
    root.setProperty("--reader-texture-url", texUrl);
    root.setProperty("--reader-texture-opacity", String(cfg.backgroundTextureOpacity ?? 0.35));

    const body = document.body;
    const isPaginatedMode = cfg.readingFlow === "paginated" && cfg.writingMode !== "vertical-rl";
    document.documentElement.classList.toggle("mode-paginated", isPaginatedMode);
    body.classList.toggle("is-txt", !!cfg.isTxt);
    body.classList.toggle("is-dark-theme", !!cfg.isDark);
    body.classList.toggle("mode-paginated", isPaginatedMode);
    body.classList.toggle("mode-scrolled", !isPaginatedMode);
    body.classList.toggle("writing-vertical-rl", cfg.writingMode === "vertical-rl");
    body.classList.toggle("override-font", !!cfg.overrideBookFont || !!cfg.isTxt);
    const overrideLayout = !!cfg.overrideBookLayout || !!cfg.isTxt;
    body.classList.toggle("override-layout", overrideLayout);
    body.classList.toggle("override-color", !!cfg.overrideBookColor || !!cfg.isTxt || !!cfg.isDark);
    body.classList.toggle("dark-dim-images", !!cfg.isDark && !!cfg.dimImagesInDark);
    body.classList.toggle("dark-invert-images", !!cfg.isDark && !!cfg.invertTransparentImagesInDark);

    if (overrideLayout && !cfg.isTxt && !inlineLineHeightsStripped && contentEl) {
      inlineLineHeightsStripped = true;
      const styled = contentEl.querySelectorAll("[style]");
      for (let i = 0; i < styled.length; i++) {
        const el = styled[i];
        if (el.matches("sup, sub, .reader-footnote-ref, .reader-footnote-ref *, h1, h2, h3, h4, h5, h6, pre, code")) {
          continue;
        }
        if (el.style.lineHeight) {
          el.style.removeProperty("line-height");
        }
      }
    }

    recalcLayout(preserveOffset, silent);
    if (pendingNotes.length > 0) renderHighlightsInternal(pendingNotes);
  }

  // Maps a horizontal offset inside the paginated content to a page index.
  //
  // A restored anchor was captured as the first character of a page, so it should land
  // exactly on a page boundary. After a relayout (different window width, font metrics,
  // or column count) that same character can measure a fraction of a pixel short of the
  // boundary, and floor() then rounds down: the book reopened one page early, which is
  // the "closing after paging lands on the previous page" bug.
  //
  // Rather than a fixed nudge, snap to the nearest boundary when the offset is within a
  // hair of it, and otherwise floor as before. Anything genuinely mid-page still floors.
  function pageIndexForOffset(absX) {
    if (!(stridePx > 0)) return 0;
    const nearest = Math.round(absX / stridePx);
    const distance = Math.abs(absX - nearest * stridePx);
    const snapTolerance = Math.min(6, stridePx * 0.05);
    const raw = distance <= snapTolerance ? nearest : Math.floor(absX / stridePx);
    return Math.max(0, Math.min(pageTotal - 1, raw));
  }

  function resolvePaginatedPageForLocator(locator) {
    if (!clipEl || !contentEl || !locator) return -1;
    if (locator.startsWith("frac:")) {
      const f = Math.max(0, Math.min(1, parseFloat(locator.slice(5)) || 0));
      return Math.round(f * Math.max(0, pageTotal - 1));
    }
    let rect = null;
    if (locator.startsWith("char:")) {
      const offset = parseInt(locator.slice(5), 10) || 0;
      const range = rangeForCharOffsets(offset, offset + 1);
      rect = firstNonZeroRangeRect(range);
    } else if (locator.startsWith("range:")) {
      const s = parseInt(locator.slice(6).split(":")[0], 10) || 0;
      const range = rangeForCharOffsets(s, s + 1);
      rect = firstNonZeroRangeRect(range);
    } else {
      const el =
        document.getElementById(locator) ||
        document.querySelector("[name='" + CSS.escape(locator) + "']");
      if (el) {
        rect = rectForElementOrAnchor(el);
      }
    }
    if (!rect) return -1;
    const clipRect = clipEl.getBoundingClientRect();
    const originX = clipRect.left + contentLeftPx;
    const absX = rect.left - originX - currentContentTx;
    return pageIndexForOffset(absX);
  }

  function applyRestoreLocatorScrolled(locator) {
    if (!contentEl || !locator) return;
    if (locator.startsWith("frac:")) {
      const f = Math.max(0, Math.min(1, parseFloat(locator.slice(5)) || 0));
      markProgrammaticScroll(350);
      const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
      window.scrollTo(0, f * maxScroll);
      return;
    }
    let rect = null;
    if (locator.startsWith("char:")) {
      const offset = parseInt(locator.slice(5), 10) || 0;
      const range = rangeForCharOffsets(offset, offset + 1);
      rect = firstNonZeroRangeRect(range);
    } else if (locator.startsWith("range:")) {
      const s = parseInt(locator.slice(6).split(":")[0], 10) || 0;
      const range = rangeForCharOffsets(s, s + 1);
      rect = firstNonZeroRangeRect(range);
    } else {
      const el =
        document.getElementById(locator) ||
        document.querySelector("[name='" + CSS.escape(locator) + "']");
      if (el) {
        rect = rectForElementOrAnchor(el);
      }
    }
    if (rect) {
      markProgrammaticScroll(350);
      window.scrollTo(0, Math.max(0, window.scrollY + rect.top - 48));
    }
  }

  function jumpToRangeInternal(range, silent, preservePinnedAnchor) {
    if (!clipEl || !contentEl) return;
    cancelOngoingAnimation();
    const rect = firstNonZeroRangeRect(range);
    if (!rect) return;
    resizeAnchor = -1;
    if (!preservePinnedAnchor) {
      pinnedRestoreAnchor = "";
    }
    if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
      const clipRect = clipEl.getBoundingClientRect();
      const originX = clipRect.left + contentLeftPx;
      const absX = rect.left - originX - currentContentTx;
      pageIndex = pageIndexForOffset(absX);
      applyPageTransform(silent);
    } else {
      markProgrammaticScroll(350);
      window.scrollTo(0, Math.max(0, window.scrollY + rect.top - 48));
      if (!silent) notifyPosition();
    }
  }

  function rectForElementOrAnchor(el) {
    if (!el) return null;
    const r = document.createRange();
    r.selectNodeContents(el);
    let rect = firstNonZeroRangeRect(r) || r.getBoundingClientRect();
    if (rect.width === 0 && rect.height === 0) {
      rect = el.getBoundingClientRect();
    }
    if (rect.width === 0 && rect.height === 0 && el.parentElement) {
      rect = el.parentElement.getBoundingClientRect();
    }
    return rect;
  }

  function jumpToElementInternal(el, silent, preservePinnedAnchor) {
    if (!clipEl || !contentEl || !el) return;
    cancelOngoingAnimation();
    resizeAnchor = -1;
    if (!preservePinnedAnchor) {
      pinnedRestoreAnchor = "";
    }
    const rect = rectForElementOrAnchor(el);
    if (!rect) return;
    if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
      const clipRect = clipEl.getBoundingClientRect();
      const originX = clipRect.left + contentLeftPx;
      const absX = rect.left - originX - currentContentTx;
      pageIndex = pageIndexForOffset(absX);
      applyPageTransform(silent);
    } else {
      markProgrammaticScroll(350);
      window.scrollTo(0, Math.max(0, window.scrollY + rect.top - 48));
      if (!silent) notifyPosition();
    }
  }

  function goToAnchorInternal(locator, silent) {
    if (isCustomSelectionMode() && customSelActive) {
      window.ReaderBridge.clearSelection();
    }
    cancelOngoingAnimation();
    resizeAnchor = -1;
    pinnedToLast = locator === "__LAST__";
    pinnedRestoreAnchor = (locator && locator !== "__LAST__") ? locator : "";
    if (!locator) {
      pageIndex = 0;
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        applyPageTransform(silent);
      } else {
        markProgrammaticScroll(350);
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
          markProgrammaticScroll(350);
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
        markProgrammaticScroll(350);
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
        jumpToRangeInternal(range, silent, true);
        return;
      }
    } else if (locator.startsWith("range:")) {
      const s = parseInt(locator.slice(6).split(":")[0], 10) || 0;
      const range = rangeForCharOffsets(s, s + 1);
      if (range) {
        jumpToRangeInternal(range, silent, true);
        return;
      }
    } else {
      const el =
        document.getElementById(locator) ||
        document.querySelector("[name='" + CSS.escape(locator) + "']");
      if (el) {
        jumpToElementInternal(el, silent, true);
        return;
      }
    }
    pinnedRestoreAnchor = "";
    pageIndex = 0;
    applyPageTransform(silent);
  }

  function scrollToSearchInternal(query, silent, nearOffset) {
    clearMarks("reader-search-hit");
    if (!query || !contentEl) return false;
    const q = String(query).trim().toLowerCase();
    if (!q) return false;
    const nodes = collectTextNodes(contentEl);
    const full = nodes.map((n) => n.nodeValue).join("").toLowerCase();
    const useNear = Number.isFinite(nearOffset) && nearOffset >= 0;
    let bestPos = -1;
    let bestDist = Infinity;
    let fromIdx = 0;
    while (fromIdx <= full.length - q.length) {
      const idx = full.indexOf(q, fromIdx);
      if (idx < 0) break;
      if (!useNear) {
        bestPos = idx;
        break;
      }
      const dist = Math.abs(idx - nearOffset);
      if (dist < bestDist) {
        bestDist = dist;
        bestPos = idx;
        if (dist === 0) break;
      }
      fromIdx = idx + Math.max(1, q.length);
    }
    if (bestPos < 0) return false;
    wrapCharRange(bestPos, bestPos + q.length, "reader-search-hit", null);
    const hit = contentEl.querySelector("mark.reader-search-hit");
    if (hit) {
      const r = document.createRange();
      r.selectNodeContents(hit);
      pinnedRestoreAnchor = "char:" + bestPos;
      jumpToRangeInternal(r, silent, true);
      return true;
    }
    return false;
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
        if (!/[\s\u00AD\u200B-\u200D\uFEFF]/.test(ch)) {
          normAll += ch.toLowerCase();
          normToRawStart.push(rawPos + i);
          normToRawEnd.push(rawPos + i + 1);
        }
      }
      rawPos += s.length;
    }
    const target = String(snippet).replace(/[\s\u00AD\u200B-\u200D\uFEFF]+/g, "").toLowerCase();
    if (!target) return;

    const searchPrimary = target === lastTtsTarget
      ? Math.max(0, lastTtsNormIdx)
      : Math.max(0, lastTtsEndNormIdx);
    const searchNear = Math.max(0, lastTtsNormIdx - 40);
    let idx = normAll.indexOf(target, searchPrimary);
    if (idx < 0) idx = normAll.indexOf(target, searchNear);
    if (idx < 0) idx = normAll.indexOf(target);
    let matchLen = target.length;

    if (idx < 0) {
      const punctRe = /[\p{P}\p{S}\s\u00AD\u200B-\u200D\uFEFF]/u;
      let strippedAll = "";
      const strippedToNorm = [];
      for (let i = 0; i < normAll.length; i++) {
        if (!punctRe.test(normAll[i])) {
          strippedAll += normAll[i];
          strippedToNorm.push(i);
        }
      }
      const strippedTarget = target.replace(/[\p{P}\p{S}\s\u00AD\u200B-\u200D\uFEFF]+/gu, "");
      if (strippedTarget.length >= 2) {
        let sIdx = strippedAll.indexOf(strippedTarget);
        if (sIdx >= 0 && sIdx + strippedTarget.length <= strippedToNorm.length) {
          idx = strippedToNorm[sIdx];
          matchLen = strippedToNorm[sIdx + strippedTarget.length - 1] - idx + 1;
        }
      }
    }

    if (idx < 0) {
      for (const probeLen of [18, 10, 5]) {
        if (target.length < probeLen) continue;
        const probe = target.slice(0, probeLen);
        idx = normAll.indexOf(probe, searchPrimary);
        if (idx < 0) idx = normAll.indexOf(probe, searchNear);
        if (idx < 0) idx = normAll.indexOf(probe);
        if (idx >= 0) {
          matchLen = probe.length;
          break;
        }
      }
    }

    if (idx >= 0 && idx + matchLen <= normToRawEnd.length) {
      lastTtsNormIdx = idx;
      lastTtsEndNormIdx = idx + matchLen;
      lastTtsTarget = target;
      const rawStart = normToRawStart[idx];
      const rawEnd = normToRawEnd[idx + matchLen - 1];
      wrapCharRange(rawStart, rawEnd, "reader-tts-active", null);
      if (autoFollow) {
        if (!isTtsMarkVisibleInViewport()) {
          const hit = contentEl.querySelector("mark.reader-tts-active");
          if (hit) {
            const r = document.createRange();
            r.selectNodeContents(hit);
            jumpToRangeInternal(r, silent);
          }
        }
      } else if (!isPointerDown && !isAnimationRunning() && isTtsMarkVisibleInViewport()) {
        callNative("onTtsMarkVisible");
      }
    }
  }

  function handleTouchCancel() {
    clearCustomLongPressTimer();
    if (isCustomSelectionMode()) {
      const wasDragHandle = customDragHandle;
      const wasTapInside = customTapInsideSel;
      const dt = Date.now() - touchStartTime;
      const moved = Math.hypot(lastMoveX - touchStartX, lastMoveY - touchStartY);
      customDragHandle = null;
      customLongPressActive = false;
      customTapInsideSel = false;
      abortDragAndRestore();
      if (wasDragHandle && customSelActive) {
        lastTouchEndMs = Date.now();
        notifySelectionState();
        if (wasDragHandle === "start" || wasDragHandle === "end") {
          requestSelectionMenu();
        }
      } else if (wasTapInside && customSelActive && dt < 360 && moved < 12) {
        lastTouchEndMs = Date.now();
        requestSelectionMenu();
      }
      return;
    }
    const startedInsideSel = touchStartedInsideSelection;
    const retapRange = savedRetapRange;
    const dt = Date.now() - touchStartTime;
    const moved = Math.abs(lastMoveX - touchStartX);
    touchStartedInsideSelection = false;
    savedRetapRange = null;
    abortDragAndRestore();
    if (startedInsideSel && dt < 360 && moved < 12) {
      lastTouchEndMs = Date.now();
      triggerSelectionRetap(retapRange);
    }
  }

  function resetDragState() {
    isPointerDown = false;
    activeTouchId = null;
    touchStartX = 0;
    touchStartY = 0;
    touchStartTime = 0;
    dragMode = null;
    dragAxisLocked = false;
    dragIsHorizontal = false;
    dragRawDx = 0;
    dragDeadZoneOffset = 0;
    dragSamples = [];
    dragVelocity = 0;
    dragBaseTx = null;
  }

  function abortDragAndRestore() {
    clearCustomLongPressTimer();
    customDragHandle = null;
    customLongPressActive = false;
    customTapInsideSel = false;
    const wasHDrag = dragMode === "hscroll" || macDragActive;
    const orig = dragStartPage;
    macDragActive = false;
    macDragRawDx = 0;
    hideScrollHint();
    cancelOngoingAnimation(true);
    if (wasHDrag) {
      pageIndex = Math.max(0, Math.min(pageTotal - 1, orig));
      const settledTx = -Math.round(pageIndex * stridePx);
      if (Math.abs(currentContentTx - settledTx) > 0.5) {
        applyPageTransform(true);
      }
    }
    resetDragState();
    schedulePendingPositionFlush();
  }

  function applyHorizontalDragOffset(dx) {
    if (effectiveAnim() !== "push") return;
    pinnedToLast = false;
    const settledTx = -Math.round(pageIndex * stridePx);
    const baseTx = dragBaseTx !== null ? dragBaseTx : settledTx;
    const atPrevBookEdge = pageIndex <= 0 && dx > 0 && currentCfg.hasPrevChapter === false;
    const atNextBookEdge = pageIndex >= pageTotal - 1 && dx < 0 && currentCfg.hasNextChapter === false;
    const atPrevChapterEdge = pageIndex <= 0 && dx > 0 && currentCfg.hasPrevChapter !== false;
    const atNextChapterEdge = pageIndex >= pageTotal - 1 && dx < 0 && currentCfg.hasNextChapter !== false;
    if (currentCfg && currentCfg.nativeChapterPager && (atPrevChapterEdge || atNextChapterEdge)) {
      if (Math.abs(currentContentTx - settledTx) > 0.5) {
        setContentTx(settledTx, false);
      }
      return;
    }
    const minBookTx = -(Math.max(0, pageTotal - 1) * stridePx);
    const rawTx = baseTx + Math.max(-stridePx, Math.min(stridePx, dx));
    if (atPrevBookEdge && rawTx > 0) {
      const damped = Math.tanh(rawTx / 140) * 64;
      setContentTx(damped, false);
    } else if (atNextBookEdge && rawTx < minBookTx) {
      const over = rawTx - minBookTx;
      const damped = Math.tanh(over / 140) * 64;
      setContentTx(minBookTx + damped, false);
    } else {
      setContentTx(rawTx, false);
    }
  }

  function settleHorizontalDrag(dir, committed, hadHDrag, baseDur) {
    if (dir === 0) {
      applyPageTransform(true);
      return;
    }
    if (committed) {
      pinnedRestoreAnchor = "";
      resizeAnchor = -1;
      notifyUserNavigate();
    }
    pinnedToLast = false;
    const boundaryPage = pageIndex + dir;
    if (boundaryPage < 0 || boundaryPage >= pageTotal) {
      const canCross = dir < 0
        ? (!currentCfg || currentCfg.hasPrevChapter !== false)
        : (!currentCfg || currentCfg.hasNextChapter !== false);
      if (!canCross) {
        if (committed) {
          triggerChapterBoundary(dir);
        }
        animateContentTo(currentContentTx, -pageIndex * stridePx, 160, () => {
          applyPageTransform(true);
        });
        return;
      }
      if (currentCfg && currentCfg.nativeChapterPager) {
        applyPageTransform(true);
        if (committed) {
          triggerChapterBoundary(dir);
        }
        return;
      }
      if (effectiveAnim() === "push" && hadHDrag) {
        const targetPage = committed ? boundaryPage : pageIndex;
        const toTx = -Math.round(targetPage * stridePx);
        const remainingFrac = Math.min(1, Math.abs(toTx - currentContentTx) / Math.max(1, stridePx));
        const dur = Math.max(100, Math.min(baseDur + 10, Math.round(remainingFrac * baseDur)));
        animateContentTo(currentContentTx, toTx, dur, () => {
          if (committed) {
            triggerChapterBoundary(dir);
          } else {
            applyPageTransform(true);
          }
        });
        return;
      }
      if (committed) {
        turnPaginatedPage(dir);
      } else if (hadHDrag) {
        applyPageTransform(true);
      }
      return;
    }

    if (effectiveAnim() === "push" && hadHDrag) {
      const targetPage = committed ? pageIndex + dir : pageIndex;
      const toTx = -Math.round(targetPage * stridePx);
      const remainingFrac = Math.min(1, Math.abs(toTx - currentContentTx) / Math.max(1, stridePx));
      const dur = Math.max(100, Math.min(baseDur + 10, Math.round(remainingFrac * baseDur)));
      if (committed) {
        pinnedRestoreAnchor = "";
        resizeAnchor = -1;
        pageIndex = targetPage;
        notifyPageHint();
        pendingPositionNotify = true;
      }
      animateContentTo(currentContentTx, toTx, dur, (wasInterrupted) => {
        pageIndex = targetPage;
        const shouldNotify = committed || pendingPositionNotify;
        applyPageTransform(Boolean(wasInterrupted) || !shouldNotify);
      });
      return;
    }

    if (committed) {
      turnPaginatedPage(dir);
    } else if (hadHDrag) {
      applyPageTransform(true);
    }
  }

  function findHighlightMarkAt(target, clientX, clientY) {
    const rawEl = target && target.nodeType === 3 ? target.parentElement : target;
    if (rawEl && rawEl.closest) {
      const direct = rawEl.closest("mark.reader-hl");
      if (direct && direct.dataset.noteId) return direct;
    }
    if (document.elementFromPoint && Number.isFinite(clientX) && Number.isFinite(clientY)) {
      const ptEl = document.elementFromPoint(clientX, clientY);
      const el = ptEl && ptEl.nodeType === 3 ? ptEl.parentElement : ptEl;
      if (el && el.closest) {
        const fromPt = el.closest("mark.reader-hl");
        if (fromPt && fromPt.dataset.noteId) return fromPt;
      }
    }
    return null;
  }

  function extractReadSnippetAtChar(startChar) {
    if (!contentEl) return "";
    const nodes = collectTextNodes(contentEl);
    const full = nodes.map((n) => n.nodeValue).join("");
    if (!full) return "";
    const safeStart = Math.max(0, Math.min(startChar, full.length - 1));
    let sentStart = safeStart;
    const lookbackMin = Math.max(0, safeStart - 80);
    for (let i = safeStart - 1; i >= lookbackMin; i--) {
      if (/[。！？!?\n\r]/.test(full[i])) {
        sentStart = i + 1;
        break;
      }
      if (i === lookbackMin) {
        sentStart = safeStart;
      }
    }
    while (sentStart < full.length && /[\s\u00A0\u200B-\u200D\uFEFF]/.test(full[sentStart])) {
      sentStart += 1;
    }
    const candidate = full.slice(sentStart, Math.min(full.length, sentStart + 80)).trim();
    return candidate.slice(0, 60);
  }

  function findTouchById(touchList, id) {
    if (!touchList || touchList.length === 0) return null;
    if (id === null || id === undefined) return null;
    for (let i = 0; i < touchList.length; i++) {
      if (touchList[i].identifier === id) return touchList[i];
    }
    return null;
  }

  function setupListeners() {
    document.addEventListener("touchstart", (e) => {
      if (touchHeartbeatTimer === null) {
        touchHeartbeatTimer = setTimeout(() => {
          touchHeartbeatTimer = null;
          callNative("onTouchHeartbeat");
        }, 0);
      }
      const now = Date.now();
      if (e.touches.length > 1) {
        if (e.changedTouches.length !== 1 || (isPointerDown && now - lastMoveTime <= 1200)) {
          abortDragAndRestore();
          return;
        }
        resetDragState();
      } else if (isPointerDown) {
        abortDragAndRestore();
      }
      const frozeMidAnim = freezeOngoingAnimationForTouch();
      hideScrollHint();

      const t = e.touches.length > 1 ? e.changedTouches[0] : e.touches[0];
      if (!t) return;
      activeTouchId = t.identifier;
      touchStartX = t.clientX;
      touchStartY = t.clientY;
      touchStartTime = now;
      lastMoveX = t.clientX;
      lastMoveY = t.clientY;
      lastMoveTime = now;
      dragVelocity = 0;
      dragRawDx = 0;
      dragDeadZoneOffset = 0;
      dragSamples = [{ x: t.clientX, t: performance.now() }];
      dragBaseTx = frozeMidAnim ? currentContentTx : null;
      dragStartPage = pageIndex;
      isPointerDown = true;
      dragMode = null;
      dragAxisLocked = false;
      dragIsHorizontal = false;

      if (isCustomSelectionMode()) {
        clearCustomLongPressTimer();
        customDragHandle = null;
        customLongPressActive = false;
        customTapInsideSel = false;
        hadSelectionAtTouchStart = hasNonEmptySelection();
        touchStartedInsideSelection = false;
        savedRetapRange = null;

        if (e.touches.length === 1) {
          const handleHit = customSelActive ? hitTestCustomHandles(t.clientX, t.clientY) : null;
          if (handleHit) {
            customDragHandle = handleHit.which;
            customDragOffsetY = handleHit.offsetY;
            callNative("onSelectionMenuDismissed");
          } else if (customSelActive && isPointInsideCustomSelection(t.clientX, t.clientY, 14)) {
            customTapInsideSel = true;
          } else if (!customSelActive) {
            customLongPressTimer = setTimeout(() => {
              customLongPressTimer = null;
              if (!isPointerDown || !isCustomSelectionMode() || customSelActive) return;
              if (Math.hypot(lastMoveX - touchStartX, lastMoveY - touchStartY) > 10) return;
              const hit = findCharAtPoint(lastMoveX, lastMoveY, false);
              if (!hit || !hit.inside) return;
              const wordRange = expandCharToWord(hit.char);
              if (!wordRange || wordRange.end <= wordRange.start) return;
              const quote = extractCustomSelectionQuote(wordRange.start, wordRange.end);
              if (!quote) return;
              customSelActive = true;
              customSelStart = wordRange.start;
              customSelEnd = wordRange.end;
              customLongPressActive = true;
              customDragHandle = "longpress";
              customDragAnchorStart = wordRange.start;
              customDragAnchorEnd = wordRange.end;
              customDragOffsetY = 0;
              if (renderCustomSelectionOverlay()) {
                callNative("onSelectionHaptic");
                notifySelectionState();
              }
            }, 350);
          }
        }
        return;
      }

      hadSelectionAtTouchStart = hasNonEmptySelection();
      if (hadSelectionAtTouchStart && isPointInsideSelection(t.clientX, t.clientY, 16)) {
        touchStartedInsideSelection = true;
        try {
          const s = window.getSelection();
          savedRetapRange = s && s.rangeCount > 0 ? s.getRangeAt(0).cloneRange() : null;
        } catch (_) {
          savedRetapRange = null;
        }
      } else {
        touchStartedInsideSelection = false;
        savedRetapRange = null;
      }
    }, { passive: true });

    document.addEventListener("touchmove", (e) => {
      if (!isPointerDown || !currentCfg) return;
      if (e.touches.length > 1 && e.changedTouches.length > 1) {
        abortDragAndRestore();
        return;
      }
      const touch = findTouchById(e.touches, activeTouchId);
      if (!touch) {
        if (Date.now() - lastMoveTime > 3000) abortDragAndRestore();
        return;
      }

      const curX = touch.clientX;
      const curY = touch.clientY;
      const dx = curX - touchStartX;
      const dy = curY - touchStartY;

      if (isCustomSelectionMode()) {
        if (customLongPressTimer && Math.hypot(dx, dy) > 10) {
          clearCustomLongPressTimer();
        }
        if (customDragHandle) {
          lastMoveX = curX;
          lastMoveY = curY;
          lastMoveTime = Date.now();
          updateCustomDragSelection(curX, curY);
          return;
        }
      }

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

      const nowMs = Date.now();
      const nowPerf = performance.now();
      const dtMove = nowMs - lastMoveTime;
      if (dtMove > 0 && dtMove < 120) {
        dragVelocity = (curX - lastMoveX) / dtMove;
      }
      lastMoveX = curX;
      lastMoveY = curY;
      lastMoveTime = nowMs;

      dragSamples.push({ x: curX, t: nowPerf });
      while (dragSamples.length > 2 && nowPerf - dragSamples[0].t > 80) {
        dragSamples.shift();
      }

      if (!dragAxisLocked) {
        if (Math.abs(dx) < 6 && Math.abs(dy) < 6) return;
        dragAxisLocked = true;
        dragIsHorizontal = Math.abs(dx) > Math.abs(dy) * 1.1;
        if (!dragIsHorizontal) return;
        dragDeadZoneOffset = dx >= 0 ? 6 : -6;
      }
      if (!dragIsHorizontal) return;

      if (hasNonEmptySelection()) {
        window.ReaderBridge.clearSelection();
        hadSelectionAtTouchStart = false;
      }

      if (!dragMode) {
        dragMode = "hscroll";
        dragStartPage = pageIndex;
      }

      dragRawDx = dx;
      const visualDx = dx - dragDeadZoneOffset;
      applyHorizontalDragOffset(visualDx);
    }, { passive: true });

    document.addEventListener("touchend", (e) => {
      lastTouchEndMs = Date.now();
      if (!isPointerDown) {
        resetDragState();
        return;
      }
      const touch = findTouchById(e.changedTouches, activeTouchId);
      if (!touch) {
        if (!findTouchById(e.touches, activeTouchId)) {
          abortDragAndRestore();
        }
        return;
      }
      const dx = touch.clientX - touchStartX;
      const dy = touch.clientY - touchStartY;
      const dt = Date.now() - touchStartTime;
      const hadHDrag = dragMode === "hscroll";
      const curRawDx = hadHDrag ? dragRawDx : dx;
      const endNow = performance.now();
      let curVel = dragVelocity;
      if (dragSamples.length >= 2) {
        const lastS = dragSamples[dragSamples.length - 1];
        if (endNow - lastS.t > 70) {
          curVel = 0;
        } else {
          let firstS = dragSamples[0];
          for (let i = dragSamples.length - 2; i >= 0; i--) {
            if (endNow - dragSamples[i].t <= 80) {
              firstS = dragSamples[i];
            } else {
              break;
            }
          }
          const dtSample = Math.max(8, lastS.t - firstS.t);
          curVel = (lastS.x - firstS.x) / dtSample;
        }
      }
      const curOrig = dragStartPage;
      const hadSelAtStart = hadSelectionAtTouchStart;
      const startedInsideSel = touchStartedInsideSelection;
      const retapRange = savedRetapRange;
      touchStartedInsideSelection = false;
      savedRetapRange = null;
      const pullDir = scrollPullDir;
      const pullAmt = scrollPullAmount;
      const wasDragHandle = customDragHandle;
      const wasTapInsideSel = customTapInsideSel;
      clearCustomLongPressTimer();
      customDragHandle = null;
      customLongPressActive = false;
      customTapInsideSel = false;
      resetDragState();
      hideScrollHint();

      if (isCustomSelectionMode()) {
        if (wasDragHandle) {
          customSuppressClickUntil = Date.now() + 450;
          if (customSelActive) {
            notifySelectionState();
            if (wasDragHandle === "start" || wasDragHandle === "end") {
              requestSelectionMenu();
            }
          }
          return;
        }
        if (customSelActive) {
          if (hadHDrag && curOrig >= 0) {
            pageIndex = Math.max(0, Math.min(pageTotal - 1, curOrig));
            applyPageTransform(true);
          }
          if (Math.abs(dx) > 48 && Math.abs(dx) > Math.abs(dy) * 1.3 && dt < 900) {
            window.ReaderBridge.clearSelection();
          } else if (wasTapInsideSel && Math.abs(dx) < 12 && Math.abs(dy) < 12 && dt < 360) {
            customSuppressClickUntil = Date.now() + 450;
            requestSelectionMenu();
            return;
          } else if (Math.abs(dx) < 12 && Math.abs(dy) < 12 && dt < 380) {
            customSuppressClickUntil = Date.now() + 450;
            window.ReaderBridge.clearSelection();
            return;
          } else {
            return;
          }
        }
      }

      if (startedInsideSel && Math.abs(dx) < 12 && Math.abs(dy) < 12 && dt < 360) {
        if (triggerSelectionRetap(retapRange)) {
          return;
        }
      }

      if (hasNonEmptySelection()) {
        if (hadHDrag && curOrig >= 0) {
          pageIndex = Math.max(0, Math.min(pageTotal - 1, curOrig));
          applyPageTransform(true);
        }
        if (hadSelAtStart && Math.abs(dx) < 12 && Math.abs(dy) < 12 && dt < 340) {
          if (isPointInsideSelection(touch.clientX, touch.clientY, 16)) {
            try {
              const s = window.getSelection();
              lastRetapRange = s && s.rangeCount > 0 ? s.getRangeAt(0).cloneRange() : retapRange;
            } catch (_) {
              lastRetapRange = retapRange;
            }
            lastRetapSelectionMs = Date.now();
            requestSelectionMenu();
            return;
          }
          lastRetapRange = null;
          lastRetapSelectionMs = 0;
          window.ReaderBridge.clearSelection();
          return;
        }
        if (Math.abs(dx) > 48 && Math.abs(dx) > Math.abs(dy) * 1.3 && dt < 900) {
          window.ReaderBridge.clearSelection();
        } else {
          if (!hadSelAtStart) {
            if (selectionTimer) {
              clearTimeout(selectionTimer);
              selectionTimer = null;
            }
            if (selectionMenuTimer) {
              clearTimeout(selectionMenuTimer);
              selectionMenuTimer = null;
            }
            const curSel = window.getSelection();
            wasSelectionActive = true;
            lastSelectionSig = curSel ? getSelectionSignature(curSel) : "";
            menuDismissedForHandleDrag = false;
          }
          notifySelectionState();
          return;
        }
      }

      const isVertical = currentCfg && currentCfg.writingMode === "vertical-rl";
      const paginated = currentCfg && currentCfg.readingFlow === "paginated" && !isVertical;

      if (!paginated && !isVertical && pullDir !== 0) {
        if (pullAmt >= 64) {
          triggerChapterBoundary(pullDir);
          return;
        }
      }

      if (!paginated && !isPointerDown && !isAnimationRunning() && isTtsMarkVisibleInViewport()) {
        callNative("onTtsMarkVisible");
      }

      if (paginated && (hadHDrag || (Math.abs(dx) > 32 && Math.abs(dx) > Math.abs(dy) * 1.15 && dt < 1200))) {
        const effectiveDx = hadHDrag ? curRawDx : dx;
        const dir = effectiveDx < 0 ? 1 : (effectiveDx > 0 ? -1 : 0);
        const directionalDist = dir > 0 ? -effectiveDx : (dir < 0 ? effectiveDx : 0);
        const directionalVel = dir > 0 ? -curVel : (dir < 0 ? curVel : 0);
        const notReversing = directionalVel >= -0.25;
        const committed =
          dir !== 0 &&
          notReversing &&
          (directionalDist > stridePx * 0.22 ||
            (directionalVel > 0.35 && directionalDist > 16) ||
            (dt < 300 && directionalDist > 28 && directionalVel >= 0));
        settleHorizontalDrag(dir, committed, hadHDrag, winWidthPx >= 760 ? 240 : 220);
        return;
      }

      if (Math.abs(dx) < 12 && Math.abs(dy) < 12 && dt < 380) {
        const rawTarget = e.target;
        const target = rawTarget && rawTarget.nodeType === 3 ? rawTarget.parentElement : rawTarget;
        // Vocabulary words sit inside (or beside) highlight spans and are more
        // specific, so they are checked first. Returning here stops the tap
        // from also reaching onTap (which turns the page).
        const vocabMark = findVocabMarkAt(rawTarget, touch.clientX, touch.clientY);
        if (vocabMark) {
          callNative("onVocabTap", vocabTapPayload(vocabMark));
          return;
        }
        const hl = findHighlightMarkAt(rawTarget, touch.clientX, touch.clientY);
        if (hl && hl.dataset.noteId) {
          callNative("onHighlightTap", hl.dataset.noteId);
          return;
        }
        if (target && target.closest) {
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
      if (paginated && !hadHDrag && !isAnimationRunning()) {
        const settledTx = -Math.round(pageIndex * stridePx);
        if (Math.abs(currentContentTx - settledTx) > 1) {
          animateContentTo(currentContentTx, settledTx, 140, (wasInterrupted) => {
            applyPageTransform(Boolean(wasInterrupted) || !pendingPositionNotify);
          });
          return;
        }
      }
      schedulePendingPositionFlush();
    }, { passive: true });

    document.addEventListener("touchcancel", handleTouchCancel, { passive: true });
    document.addEventListener("pointercancel", handleTouchCancel, { passive: true });
    window.addEventListener("blur", abortDragAndRestore);
    document.addEventListener("visibilitychange", () => {
      if (document.hidden || !document.hidden) abortDragAndRestore();
    });

    document.addEventListener("click", (e) => {
      if (
        Date.now() - lastRetapSelectionMs < 400 ||
        (isCustomSelectionMode() && (customSelActive || Date.now() < customSuppressClickUntil))
      ) {
        e.preventDefault();
        e.stopPropagation();
        return;
      }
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
          const resolvedFallbackHref = resolveEpubRelativeHref(link, rawHref);
          fetch(fnHref)
            .then((r) => (r.ok ? r.text() : ""))
            .then((html) => {
              if (!html) {
                callNative("onInternalLink", resolvedFallbackHref);
                return;
              }
              const doc = new DOMParser().parseFromString(html, "text/html");
              let target = fragId ? doc.getElementById(fragId) : null;
              if (!target && fragId) {
                target = doc.querySelector("[name='" + CSS.escape(fragId) + "']");
              }
              const body = target ? extractFootnoteBody(target, link) : "";
              if (body) {
                callNative("onFootnoteTap", label, body, rect.cx, rect.top, rect.bottom);
              } else {
                callNative("onInternalLink", resolvedFallbackHref);
              }
            })
            .catch(() => callNative("onInternalLink", resolvedFallbackHref));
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
        const id = decodeURIComponentSafe(rawHref.slice(1));
        if (
          id &&
          (document.getElementById(id) || document.querySelector("[name='" + CSS.escape(id) + "']"))
        ) {
          window.ReaderBridge.goToAnchor(id);
        }
      } else if (!/^(?:https?|reader):/i.test(rawHref) || isReaderLocalUrl(rawHref)) {
        e.preventDefault();
        callNative("onInternalLink", resolveEpubRelativeHref(link, rawHref));
      } else {
        e.preventDefault();
      }
    });

    // Desktop / mouse / trackpad interactions (macOS & iPad trackpad)
    document.addEventListener("mousedown", (e) => {
      mouseDownX = e.clientX;
      mouseDownY = e.clientY;
      hadSelectionAtMouseDown = hasNonEmptySelection();
    });

    document.addEventListener("click", (e) => {
      if (Date.now() - lastTouchEndMs < 550) return;
      if (e.button !== undefined && e.button !== 0) return;
      if (e.detail >= 2) return;
      if (Math.hypot(e.clientX - mouseDownX, e.clientY - mouseDownY) > 8) return;
      if (hadSelectionAtMouseDown) {
        hadSelectionAtMouseDown = false;
        window.ReaderBridge.clearSelection();
        return;
      }
      const rawTarget = e.target;
      const target = rawTarget && rawTarget.nodeType === 3 ? rawTarget.parentElement : rawTarget;
      if (target && target.closest && target.closest("a[href]")) return;
      if (hasNonEmptySelection()) return;

      const vocabMark = findVocabMarkAt(rawTarget, e.clientX, e.clientY);
      if (vocabMark) {
        callNative("onVocabTap", vocabTapPayload(vocabMark));
        return;
      }
      const hl = findHighlightMarkAt(rawTarget, e.clientX, e.clientY);
      if (hl && hl.dataset.noteId) {
        callNative("onHighlightTap", hl.dataset.noteId);
        return;
      }
      if (target && target.closest) {
        const img = target.closest("img");
        if (img && img.src && !img.classList.contains("reader-inline-img")) {
          const rect = img.getBoundingClientRect();
          if (rect.width >= 48 || rect.height >= 48) {
            callNative("onImageTap", img.src);
            return;
          }
        }
      }
      const nx = e.clientX / Math.max(1, window.innerWidth);
      const ny = e.clientY / Math.max(1, window.innerHeight);
      callNative("onTap", nx, ny);
    });

    window.addEventListener("wheel", (e) => {
      if (!currentCfg || currentCfg.writingMode === "vertical-rl") {
        return;
      }
      const magX = Math.abs(e.deltaX || 0);
      const magY = Math.abs(e.deltaY || 0);
      if (magX < 28 && magY < 28) return;
      const now = Date.now();
      if (now - lastWheelFlipMs < 280) return;
      lastWheelFlipMs = now;
      const delta = magX > magY ? e.deltaX : e.deltaY;
      if (delta !== 0) {
        notifyUserNavigate();
        turnPaginatedPage(delta > 0 ? 1 : -1);
      }
    }, { passive: true });

    document.addEventListener("selectionchange", () => {
      if (isCustomSelectionMode()) return;
      if (Date.now() - lastRetapSelectionMs < 600 && lastRetapRange && !hasNonEmptySelection()) {
        try {
          const sel = window.getSelection();
          if (sel) {
            sel.removeAllRanges();
            sel.addRange(lastRetapRange);
          }
        } catch (_) {}
        if (hasNonEmptySelection()) {
          return;
        }
      }
      if (
        wasSelectionActive &&
        Date.now() - lastRetapSelectionMs >= 600 &&
        (!isPointerDown || hadSelectionAtTouchStart) &&
        !touchStartedInsideSelection
      ) {
        const curSel = window.getSelection();
        const curSig = curSel && !curSel.isCollapsed && curSel.rangeCount > 0 ? getSelectionSignature(curSel) : "";
        if (curSig && curSig !== lastSelectionSig) {
          if (selectionMenuTimer) {
            clearTimeout(selectionMenuTimer);
            selectionMenuTimer = null;
          }
          if (!menuDismissedForHandleDrag) {
            menuDismissedForHandleDrag = true;
            callNative("onSelectionMenuDismissed");
          }
        }
      }
      if (selectionTimer) clearTimeout(selectionTimer);
      selectionTimer = setTimeout(() => {
        const sel = window.getSelection();
        if (!sel || sel.isCollapsed || sel.rangeCount === 0 || !sel.toString().trim()) {
          if (Date.now() - lastRetapSelectionMs < 600 && lastRetapRange) {
            try {
              if (sel) {
                sel.removeAllRanges();
                sel.addRange(lastRetapRange);
              }
            } catch (_) {}
            if (hasNonEmptySelection()) {
              return;
            }
          }
          lastRetapRange = null;
          lastRetapSelectionMs = 0;
          wasSelectionActive = false;
          lastSelectionSig = "";
          menuDismissedForHandleDrag = false;
          if (selectionMenuTimer) {
            clearTimeout(selectionMenuTimer);
            selectionMenuTimer = null;
          }
          notifySelectionState();
          return;
        }
        const sig = getSelectionSignature(sel);
        const isHandleAdjust =
          wasSelectionActive &&
          Date.now() - lastRetapSelectionMs >= 600 &&
          (!isPointerDown || hadSelectionAtTouchStart) &&
          !touchStartedInsideSelection &&
          (sig !== lastSelectionSig || menuDismissedForHandleDrag);
        if (!wasSelectionActive || sig !== lastSelectionSig || menuDismissedForHandleDrag) {
          wasSelectionActive = true;
          lastSelectionSig = sig;
          menuDismissedForHandleDrag = false;
          notifySelectionState();
          if (isHandleAdjust) {
            scheduleSelectionMenu();
          }
        }
      }, 90);
    });

    let scrollTimer = null;
    window.addEventListener("scroll", () => {
      if (currentCfg && currentCfg.readingFlow === "scrolled") {
        const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
        const clampedY = Math.max(0, Math.min(maxScroll, window.scrollY || 0));
        if (Math.abs(clampedY - lastClampedScrollY) >= 2) {
          lastClampedScrollY = clampedY;
          lastScrollMoveMs = Date.now();
          if (Date.now() > programmaticScrollUntil) {
            pinnedRestoreAnchor = "";
            resizeAnchor = -1;
            notifyUserNavigate();
          }
        }
        if (isCustomSelectionMode() && customSelActive) {
          invalidatePageCharCache();
          renderCustomSelectionOverlay();
        }
        if (scrollTimer) clearTimeout(scrollTimer);
        scrollTimer = setTimeout(notifyPosition, 150);
      }
    }, { passive: true });

    window.addEventListener("resize", () => {
      if (!currentCfg) return;
      if (isPointerDown || animRafId !== null) {
        pendingRelayout = true;
      } else {
        recalcLayout(true, false, true);
      }
    });

    if (typeof ResizeObserver !== "undefined" && stageEl) {
      const ro = new ResizeObserver(() => {
        if (!currentCfg) return;
        const { winW, winH } = measureViewport();
        if (winW === winWidthPx && winH === winHeightPx) return;
        if (isPointerDown || animRafId !== null) {
          pendingRelayout = true;
        } else {
          recalcLayout(true, false, true);
        }
      });
      ro.observe(stageEl);
    }

    if (document.fonts && document.fonts.ready) {
      const handleFontsLoaded = () => {
        if (!currentCfg || !contentEl) return;
        const { winW, winH } = measureViewport();
        const fontSizePx = Math.max(12, Math.round(currentCfg.fontSizeSp || 20));
        const isPag = currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl";
        const metricVal = isPag ? contentEl.scrollWidth : document.documentElement.scrollHeight;
        const curKey = winW + "x" + winH + ":" + metricVal + ":" + fontSizePx;
        const loadedFonts = countLoadedFonts();
        if (curKey === lastRelayoutMetricsKey && loadedFonts === lastRelayoutLoadedFontCount) return;
        if (isPointerDown || animRafId !== null) {
          pendingRelayout = true;
        } else {
          recalcLayout(true, false);
        }
      };
      document.fonts.ready.then(handleFontsLoaded);
      if (typeof document.fonts.addEventListener === "function") {
        document.fonts.addEventListener("loadingdone", handleFontsLoaded);
      }
    }
    const imgs = contentEl && (hasMediaInContent || !stageContentEnhanced) ? contentEl.querySelectorAll("img") : [];
    for (const img of imgs) {
      if (!img.complete) {
        img.addEventListener("load", () => {
          classifyImages();
          if (mediaRelayoutTimer) clearTimeout(mediaRelayoutTimer);
          mediaRelayoutTimer = setTimeout(() => {
            if (!currentCfg) return;
            if (isPointerDown || animRafId !== null) {
              pendingRelayout = true;
            } else {
              recalcLayout(true, false);
            }
          }, 80);
        }, { once: true });
      }
    }
  }

  window.ReaderBridge = {
    initChapter(configJson, notesJson, anchor, searchQuery, ttsSnippet, ttsAutoFollow) {
      lastTtsNormIdx = 0;
      lastTtsEndNormIdx = 0;
      lastTtsTarget = "";
      hasDemotedTall = false;
      boundaryInFlight = false;
      pendingRelayout = false;
      documentRevealed = false;
      pinnedToLast = anchor === "__LAST__";
      pinnedRestoreAnchor = "";
      resizeAnchor = -1;
      macDragActive = false;
      macDragRawDx = 0;
      lastAppliedConfigStr = "";
      clearCustomLongPressTimer();
      customSelActive = false;
      customSelStart = 0;
      customSelEnd = 0;
      customDragHandle = null;
      customLongPressActive = false;
      customTapInsideSel = false;
      invalidatePageCharCache();
      invalidateTextOffsetCache();
      hideCustomSelectionOverlay();
      markProgrammaticScroll(500);
      lastScrollBoundaryMs = Date.now();
      lastScrollMoveMs = 0;
      resetWheelOverscroll(true);
      cancelOngoingAnimation();
      ensureStage();
      const notes = typeof notesJson === "string" ? JSON.parse(notesJson || "[]") : (notesJson || []);
      pendingNotes = notes;
      applySettingsInternal(configJson, false, true);
      const nearOffset = anchor && anchor.startsWith("char:") ? parseInt(anchor.slice(5), 10) : -1;
      if (searchQuery) {
        const matched = scrollToSearchInternal(
          searchQuery,
          true,
          Number.isFinite(nearOffset) ? nearOffset : -1,
        );
        if (!matched) goToAnchorInternal(anchor || "", true);
      } else {
        goToAnchorInternal(anchor || "", true);
      }
      if (ttsSnippet) highlightTtsInternal(ttsSnippet, ttsAutoFollow !== false, true);
      const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
      lastClampedScrollY = Math.max(0, Math.min(maxScroll, window.scrollY || 0));
      notifyPosition();
      revealDocument();
    },

    applySettings(configJson) {
      if (typeof configJson === "string" && configJson === lastAppliedConfigStr) {
        return;
      }
      applySettingsInternal(configJson, currentCfg !== null, false);
    },

    nextPage() {
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        turnPaginatedPage(1);
      } else {
        pinnedRestoreAnchor = "";
        resizeAnchor = -1;
        const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
        if ((window.scrollY || 0) >= maxScroll - 4) {
          triggerChapterBoundary(1);
        } else {
          window.scrollBy({ top: window.innerHeight * 0.88, behavior: "smooth" });
        }
      }
    },

    prevPage() {
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        turnPaginatedPage(-1);
      } else {
        pinnedRestoreAnchor = "";
        resizeAnchor = -1;
        if ((window.scrollY || 0) <= 4) {
          triggerChapterBoundary(-1);
        } else {
          window.scrollBy({ top: -window.innerHeight * 0.88, behavior: "smooth" });
        }
      }
    },

    goToLastPage() {
      if (isCustomSelectionMode() && customSelActive) {
        window.ReaderBridge.clearSelection();
      }
      pinnedRestoreAnchor = "";
      resizeAnchor = -1;
      recalcLayout(false, true);
      pageIndex = Math.max(0, pageTotal - 1);
      applyPageTransform(false);
    },

    goToFraction(frac) {
      clearMarks("reader-search-hit");
      if (isCustomSelectionMode() && customSelActive) {
        window.ReaderBridge.clearSelection();
      }
      pinnedToLast = false;
      pinnedRestoreAnchor = "";
      resizeAnchor = -1;
      recalcLayout(false, true);
      const clamped = Math.max(0, Math.min(1, Number(frac) || 0));
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        pageIndex = Math.round(clamped * Math.max(0, pageTotal - 1));
        applyPageTransform(false);
      } else {
        markProgrammaticScroll(350);
        const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
        window.scrollTo(0, clamped * maxScroll);
        notifyPosition();
      }
    },

    goToAnchor(locator) {
      clearMarks("reader-search-hit");
      goToAnchorInternal(locator, false);
    },

    scrollToSearchQuery(query, nearOffset) {
      const near = Number.isFinite(nearOffset) ? nearOffset : -1;
      if (!scrollToSearchInternal(query, false, near) && near >= 0) {
        goToAnchorInternal("char:" + near, false);
      }
    },

    clearSearchHighlight() {
      clearMarks("reader-search-hit");
    },

    renderHighlights(notesJson) {
      ensureStage();
      const notes = typeof notesJson === "string" ? JSON.parse(notesJson) : notesJson;
      renderHighlightsInternal(notes);
      // Highlight wrappers split text nodes, so vocab marks must be rebuilt
      // afterwards or they would reference detached nodes.
      if (pendingVocabLexicon && pendingVocabLexicon.length > 0) {
        applyVocabMarksInternal(pendingVocabLexicon);
      }
    },

    /// Applies vocabulary underlines. `lexiconJson` is
    /// `[{ lemma, depth, forms: [..] }]` for every collected word.
    applyVocabMarks(lexiconJson) {
      ensureStage();
      const lexicon = typeof lexiconJson === "string" ? JSON.parse(lexiconJson) : lexiconJson;
      appliedVocabKey = JSON.stringify(lexicon || []);
      applyVocabMarksInternal(lexicon || []);
    },

    clearVocabMarks() {
      pendingVocabLexicon = null;
      appliedVocabKey = "";
      clearMarks(VOCAB_MARK_CLASS);
    },

    getSelectionJson() {
      if (isCustomSelectionMode()) {
        if (!customSelActive || customSelEnd <= customSelStart) return "";
        const quote = extractCustomSelectionQuote(customSelStart, customSelEnd);
        if (!quote) return "";
        const vocabContext = vocabContextFor(customSelStart, customSelEnd);
        return JSON.stringify({
          quote,
          startChar: customSelStart,
          endChar: customSelEnd,
          readSnippet: extractReadSnippetAtChar(customSelStart) || quote,
          ...(vocabContext || {}),
        });
      }
      const sel = window.getSelection();
      if (!sel || sel.isCollapsed || sel.rangeCount === 0) return "";
      const quote = sel.toString().trim();
      if (!quote) return "";
      const range = sel.getRangeAt(0);
      const startChar = findCharOffsetOfNode(range.startContainer, range.startOffset);
      const endChar = findCharOffsetOfNode(range.endContainer, range.endOffset);
      const minChar = Math.min(startChar, endChar);
      const maxChar = Math.max(startChar, endChar);
      const vocabContext = vocabContextFor(minChar, maxChar);
      return JSON.stringify({
        quote,
        startChar: minChar,
        endChar: maxChar,
        readSnippet: extractReadSnippetAtChar(minChar) || quote,
        ...(vocabContext || {}),
      });
    },

    getVisibleAnchorSnippet() {
      if (!contentEl || !clipEl) return "";
      const start = Math.max(0, currentAnchorOffset());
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
      clearCustomLongPressTimer();
      customSelActive = false;
      customSelStart = 0;
      customSelEnd = 0;
      customDragHandle = null;
      customLongPressActive = false;
      customTapInsideSel = false;
      hideCustomSelectionOverlay();
      const sel = window.getSelection();
      if (sel) sel.removeAllRanges();
      hadSelectionAtTouchStart = false;
      touchStartedInsideSelection = false;
      savedRetapRange = null;
      lastRetapRange = null;
      lastActiveSelectionRange = null;
      lastRetapSelectionMs = 0;
      wasSelectionActive = false;
      lastSelectionSig = "";
      menuDismissedForHandleDrag = false;
      if (selectionMenuTimer) {
        clearTimeout(selectionMenuTimer);
        selectionMenuTimer = null;
      }
      callNative("onSelectionChanged", false, 0.5, 0.0, 0.0);
    },

    handleNativeSelectionTap(clientX, clientY) {
      if (hasNonEmptySelection()) {
        if (isPointInsideSelection(clientX, clientY, 22)) {
          triggerSelectionRetap(null);
        }
        return;
      }
      if (lastActiveSelectionRange && isPointInsideRange(lastActiveSelectionRange, clientX, clientY, 22)) {
        triggerSelectionRetap(lastActiveSelectionRange);
      }
    },

    clearTtsHighlight() {
      clearMarks("reader-tts-active");
      lastTtsNormIdx = 0;
      lastTtsEndNormIdx = 0;
      lastTtsTarget = "";
    },

    highlightTtsText(snippet, autoFollow) {
      highlightTtsInternal(snippet, autoFollow, false);
    },

    setPinnedToLast(pin) {
      pinnedToLast = !!pin;
    },

    prepareForBackgroundSlot(pinToLast) {
      if (boundaryTimerId !== null) {
        clearTimeout(boundaryTimerId);
        boundaryTimerId = null;
      }
      boundaryInFlight = false;
      cancelOngoingAnimation();
      resetDragState();
      hideScrollHint();
      clearMarks("reader-search-hit");
      clearMarks("reader-tts-active");
      clearCustomLongPressTimer();
      customSelActive = false;
      customSelStart = 0;
      customSelEnd = 0;
      customDragHandle = null;
      customLongPressActive = false;
      customTapInsideSel = false;
      invalidatePageCharCache();
      invalidateTextOffsetCache();
      hideCustomSelectionOverlay();
      const sel = window.getSelection();
      if (sel && !sel.isCollapsed) {
        sel.removeAllRanges();
      }
      hadSelectionAtTouchStart = false;
      touchStartedInsideSelection = false;
      savedRetapRange = null;
      lastRetapRange = null;
      lastRetapSelectionMs = 0;
      wasSelectionActive = false;
      lastSelectionSig = "";
      menuDismissedForHandleDrag = false;
      pinnedToLast = !!pinToLast;
      pinnedRestoreAnchor = "";
      resizeAnchor = -1;
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        pageIndex = pinnedToLast ? Math.max(0, pageTotal - 1) : 0;
        applyPageTransform(true);
      }
    },

    recoverInputState() {
      if (boundaryTimerId !== null) {
        clearTimeout(boundaryTimerId);
        boundaryTimerId = null;
      }
      boundaryInFlight = false;
      abortDragAndRestore();
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        window.scrollTo(0, 0);
        applyPageTransform(true);
      }
    },

    handleNativeFallbackSwipe(dir) {
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        notifyUserNavigate();
        turnPaginatedPage(dir >= 0 ? 1 : -1);
      }
    },

    macTrackpadDrag(dx) {
      if (!currentCfg || currentCfg.readingFlow !== "paginated" || currentCfg.writingMode === "vertical-rl") {
        return;
      }
      if (!macDragActive) {
        cancelOngoingAnimation();
        macDragActive = true;
        dragStartPage = pageIndex;
      }
      if (hasNonEmptySelection() && Math.abs(dx) > 24) {
        window.ReaderBridge.clearSelection();
      }
      macDragRawDx = dx;
      applyHorizontalDragOffset(dx);
    },

    macTrackpadEnd(velX, cancelled) {
      if (!macDragActive) return;
      const effectiveDx = macDragRawDx;
      macDragActive = false;
      macDragRawDx = 0;
      if (!currentCfg || currentCfg.readingFlow !== "paginated" || currentCfg.writingMode === "vertical-rl") {
        return;
      }
      if (cancelled) {
        animateContentTo(currentContentTx, -Math.round(pageIndex * stridePx), 160, (wasInterrupted) => {
          applyPageTransform(Boolean(wasInterrupted) || !pendingPositionNotify);
        });
        return;
      }
      const dir = effectiveDx < 0 ? 1 : (effectiveDx > 0 ? -1 : 0);
      const directionalDist = Math.abs(effectiveDx);
      const directionalVel = dir > 0 ? -velX : velX;
      const committed =
        dir !== 0 &&
        directionalVel >= -0.20 &&
        (directionalDist > stridePx * 0.18 || (directionalVel > 0.30 && directionalDist > 20));
      settleHorizontalDrag(dir, committed, true, winWidthPx >= 760 ? 240 : 210);
    },

    async applyMeasureHostConfig(configJson) {
      ensureStage();
      applySettingsInternal(configJson, false, true);
      if (currentCfg && !currentCfg.customFontId && currentCfg.fontFamily === "lxgw-wenkai") {
        try {
          if (document.fonts && typeof document.fonts.load === "function") {
            await Promise.race([
              document.fonts.load("400 20px 'LXGWWenKai'", "Aa1，。的一中").catch(() => {}),
              new Promise((r) => setTimeout(r, 1200)),
            ]);
          }
        } catch (_) {}
      }
      const hasWebFont = Boolean(currentCfg && (currentCfg.customFontId || currentCfg.fontFamily === "lxgw-wenkai"));
      if (hasWebFont && document.fonts && document.fonts.ready) {
        await Promise.race([
          document.fonts.ready.catch(() => {}),
          new Promise((r) => setTimeout(r, 1200)),
        ]);
      }
    },

    measureHostHtml(innerHtml) {
      ensureStage();
      const isTxt = Boolean(currentCfg && currentCfg.isTxt);
      stageContentEnhanced = true;
      hasMediaInContent = !isTxt;
      imagesClassifiedOnce = isTxt;
      leafDivsTagged = isTxt;
      inlineLineHeightsStripped = isTxt;
      hasDemotedTall = isTxt;
      if (contentEl) {
        contentEl.innerHTML = innerHtml || "";
      }
      invalidatePageCharCache();
      invalidateTextOffsetCache();
      recalcLayout(false, true);
      return Math.max(1, pageTotal);
    },

    clearMeasureHostContent() {
      if (contentEl) {
        contentEl.innerHTML = "";
      }
      invalidatePageCharCache();
      invalidateTextOffsetCache();
    },
  };

  function isMeasureIframeMode() {
    try {
      return window.self !== window.top && /[?&]measure=1(?:&|$)/.test(window.location.search || "");
    } catch (_) {
      return /[?&]measure=1(?:&|$)/.test(window.location.search || "");
    }
  }

  function isMeasureHostMode() {
    try {
      const scripts = document.getElementsByTagName("script");
      for (let i = 0; i < scripts.length; i++) {
        if ((scripts[i].src || "").indexOf("measureHost=1") >= 0) return true;
      }
    } catch (_) {}
    return /[?&]measureHost=1(?:&|$)/.test(window.location.search || "");
  }

  function getQueryParam(name) {
    try {
      const q = (window.location.search || "").replace(/^\?/, "").split("&");
      for (let i = 0; i < q.length; i++) {
        const kv = q[i].split("=");
        if (kv[0] === name) return decodeURIComponent(kv.slice(1).join("=") || "");
      }
    } catch (_) {}
    return "";
  }

  async function runMeasureForParent(configJson) {
    ensureStage();
    applySettingsInternal(configJson, false, true);
    let waited = false;
    const hasWebFont = Boolean(currentCfg && (currentCfg.customFontId || currentCfg.fontFamily === "lxgw-wenkai"));
    if (hasWebFont && document.fonts && document.fonts.ready) {
      waited = true;
      await Promise.race([
        document.fonts.ready.catch(() => {}),
        new Promise((r) => setTimeout(r, 1200)),
      ]);
    }
    const imgs = contentEl ? Array.from(contentEl.querySelectorAll("img")) : [];
    const pendingImgs = imgs.filter((img) => !img.complete);
    if (pendingImgs.length > 0) {
      waited = true;
      await Promise.race([
        Promise.all(
          pendingImgs.map(
            (img) =>
              new Promise((resolve) => {
                img.addEventListener("load", resolve, { once: true });
                img.addEventListener("error", resolve, { once: true });
                if (typeof img.decode === "function") {
                  img.decode().then(resolve, resolve);
                }
              })
          )
        ),
        new Promise((r) => setTimeout(r, 400)),
      ]);
    }
    if (waited) {
      recalcLayout(false, true);
    }
    return Math.max(1, pageTotal);
  }

  if (isMeasureIframeMode()) {
    const mToken = getQueryParam("mToken");
    window.addEventListener("message", async (ev) => {
      const data = ev && ev.data;
      if (!data || data.type !== "reader-measure-run" || data.token !== mToken) return;
      let pages = 1;
      try {
        pages = await runMeasureForParent(data.configJson);
      } catch (_) {
        pages = Math.max(1, pageTotal || 1);
      }
      try {
        window.parent.postMessage({ type: "reader-measure-result", token: mToken, pageTotal: pages }, "*");
      } catch (_) {}
    });
    const notifyParentReady = () => {
      try {
        window.parent.postMessage({ type: "reader-measure-ready", token: mToken }, "*");
      } catch (_) {}
    };
    if (document.readyState === "loading") {
      document.addEventListener("DOMContentLoaded", notifyParentReady);
    } else {
      notifyParentReady();
    }
  } else if (!isMeasureHostMode()) {
    const bootOnDomReady = () => {
      let booted = false;
      let bootId = 0;
      const bootEl = document.getElementById("reader-boot-data");
      if (bootEl) {
        const raw = bootEl.textContent || "";
        if (bootEl.parentNode) bootEl.parentNode.removeChild(bootEl);
        try {
          const payload = JSON.parse(raw);
          if (payload && typeof payload.configJson === "string" && payload.configJson.length > 0) {
            bootId = Number(payload.bootId) || 0;
            window.ReaderBridge.initChapter(
              payload.configJson,
              payload.notesJson || "[]",
              payload.anchor || "",
              payload.searchQuery || "",
              payload.ttsSnippet || "",
              payload.ttsAutoFollow !== false
            );
            booted = true;
          }
        } catch (_) {
          booted = false;
        }
      }
      if (!booted) {
        ensureStage();
      }
      setupListeners();
      if (booted) {
        callNative("onBridgeBootReady", bootId);
      } else {
        callNative("onBridgeReady");
      }
    };

    revealTimerId = setTimeout(revealDocument, 1200);
    if (document.readyState === "loading") {
      document.addEventListener("DOMContentLoaded", bootOnDomReady);
    } else {
      bootOnDomReady();
    }
  }
})();
