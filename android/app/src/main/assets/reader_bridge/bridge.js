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

  let clipEl = null;
  let contentEl = null;
  let overlayEl = null;
  let currentCfg = null;
  let pageIndex = 0;
  let pageTotal = 1;
  let stridePx = 1;
  let colWidthPx = 1;
  let gapPx = 24;
  let activeCols = 1;
  let clipWidthPx = 1;
  let clipHeightPx = 1;
  let pendingNotes = [];
  let touchStartX = 0;
  let touchStartY = 0;
  let touchStartTime = 0;
  let isPointerDown = false;
  let dragMode = null; // null | "hscroll"
  let dragAxisLocked = false;
  let dragIsHorizontal = false;
  let dragOrigPage = 0;
  let dragTargetPage = 0;
  let dragDir = 0;
  let dragAnimKind = "none";
  let dragProgress = 0;
  let animRafId = null;
  let activeAnimFinalize = null;
  let turnDom = null;
  let selectionTimer = null;
  let mediaRelayoutTimer = null;
  let lastTtsNormIdx = 0;

  function ensureStage() {
    if (!clipEl || !contentEl) {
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
      document.body.appendChild(clipEl);
    }
    if (!overlayEl) {
      overlayEl = document.createElement("div");
      overlayEl.id = "reader-turn-overlay";
      document.body.appendChild(overlayEl);
    }
    classifyImages();
  }

  function classifyImages() {
    if (!contentEl) return;
    const media = contentEl.querySelectorAll("img, svg");
    for (const el of media) {
      if (el.closest("#reader-turn-overlay")) continue;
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
    const nodes = collectTextNodes(contentEl);
    const clipRect = clipEl.getBoundingClientRect();
    const minLeft = clipRect.left + 2;
    const maxRight = clipRect.right - 2;
    const minTop = clipRect.top + 2;
    const maxBottom = clipRect.bottom - 2;
    const isPaginated = currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl";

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
    for (const m of marks) {
      const parent = m.parentNode;
      if (!parent) continue;
      while (m.firstChild) parent.insertBefore(m.firstChild, m);
      parent.removeChild(m);
      parent.normalize();
    }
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
    if (!contentEl) return;
    const map = {
      "inline-block": "block",
      "inline-flex": "flex",
      "inline-grid": "grid",
      "inline-table": "table",
    };
    const all = contentEl.querySelectorAll("*");
    for (const el of all) {
      if (el.classList.contains("reader-inline-img") || el.classList.contains("reader-inline-link")) {
        continue;
      }
      const cs = window.getComputedStyle(el);
      const rep = map[cs.display];
      if (rep && el.getBoundingClientRect().height > maxHeightPx) {
        el.style.setProperty("display", rep, "important");
      }
    }
  }

  function cancelOngoingAnimation() {
    if (animRafId !== null) {
      cancelAnimationFrame(animRafId);
      animRafId = null;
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
    if (overlayEl) {
      overlayEl.style.display = "none";
      overlayEl.innerHTML = "";
    }
  }

  function buildTurnPageClone(forPageIndex) {
    const clone = contentEl.cloneNode(true);
    clone.removeAttribute("id");
    clone.className = "turn-page-clone";
    clone.querySelectorAll("[id]").forEach((el) => el.removeAttribute("id"));
    clone.style.transform = "translate3d(" + (-Math.round(forPageIndex * stridePx)) + "px, 0, 0)";
    return clone;
  }

  function setupTurnOverlay(animKind, snapshotPageIndex) {
    clearTurnOverlay();
    if (!overlayEl || animKind === "push" || animKind === "none") return null;

    if (animKind === "slide") {
      const sheet = document.createElement("div");
      sheet.className = "turn-slide-sheet";
      sheet.appendChild(buildTurnPageClone(snapshotPageIndex));
      overlayEl.appendChild(sheet);
      overlayEl.style.display = "block";
      return { kind: "slide", sheet };
    }

    if (animKind === "curl") {
      const frontClip = document.createElement("div");
      frontClip.className = "turn-front-clip";
      frontClip.appendChild(buildTurnPageClone(snapshotPageIndex));

      const curlBack = document.createElement("div");
      curlBack.className = "turn-curl-back";
      const backInner = document.createElement("div");
      backInner.className = "turn-curl-back-inner";
      backInner.style.width = clipWidthPx + "px";
      backInner.appendChild(buildTurnPageClone(snapshotPageIndex));
      const sheen = document.createElement("div");
      sheen.className = "turn-curl-sheen";
      curlBack.appendChild(backInner);
      curlBack.appendChild(sheen);

      const curlShadow = document.createElement("div");
      curlShadow.className = "turn-curl-shadow";

      overlayEl.appendChild(frontClip);
      overlayEl.appendChild(curlBack);
      overlayEl.appendChild(curlShadow);
      overlayEl.style.display = "block";
      return { kind: "curl", frontClip, curlBack, backInner, curlShadow };
    }
    return null;
  }

  function renderTurnOverlayProgress(dom, dir, p) {
    if (!dom) return;
    const W = clipWidthPx;
    const clamped = Math.max(0, Math.min(1, p));
    if (dom.kind === "slide") {
      const tx = dir > 0 ? -clamped * W : -(1 - clamped) * W;
      dom.sheet.style.transform = "translate3d(" + tx.toFixed(1) + "px, 0, 0)";
      return;
    }
    if (dom.kind === "curl") {
      const foldX = dir > 0 ? W * (1 - clamped) : W * clamped;
      const peeled = W - foldX;
      const curlW = Math.max(0, Math.min(W * 0.25, peeled * 0.48));
      const shadowW = Math.max(0, Math.min(44, Math.max(12, curlW * 0.55), W - foldX));
      const shadowOpacity = Math.max(0, Math.min(1, Math.min(foldX / 36, (W - foldX) / 20)));

      dom.frontClip.style.width = Math.max(0, foldX).toFixed(1) + "px";
      dom.curlBack.style.left = (foldX - curlW).toFixed(1) + "px";
      dom.curlBack.style.width = curlW.toFixed(1) + "px";
      dom.curlShadow.style.left = foldX.toFixed(1) + "px";
      dom.curlShadow.style.width = shadowW.toFixed(1) + "px";
      dom.curlShadow.style.opacity = shadowOpacity.toFixed(2);
    }
  }

  function animateTurnTransition(animKind, dom, dir, fromP, toP, commitFinal, onDone) {
    const duration = animKind === "curl" ? 290 : 210;
    const startTs = performance.now();
    activeAnimFinalize = () => {
      onDone(commitFinal);
      clearTurnOverlay();
    };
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
    const anchor = preserveOffset ? currentAnchorOffset() : -1;
    const winW = Math.max(300, Math.floor(window.innerWidth));
    const winH = Math.max(200, Math.floor(window.innerHeight));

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

      clipWidthPx = exactClipW;
      clipHeightPx = exactClipH + 6;

      // Leave 6px bottom clip buffer below the multicol container so descenders/subpixel baselines never slice mid-character.
      clipEl.style.position = "fixed";
      clipEl.style.left = leftPx + "px";
      clipEl.style.top = topPx + "px";
      clipEl.style.width = clipWidthPx + "px";
      clipEl.style.height = clipHeightPx + "px";
      clipEl.style.right = "";
      clipEl.style.bottom = "";

      if (overlayEl) {
        overlayEl.style.left = leftPx + "px";
        overlayEl.style.top = topPx + "px";
        overlayEl.style.width = clipWidthPx + "px";
        overlayEl.style.height = clipHeightPx + "px";
      }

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
      applyPageTransform(false, silent);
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

  function applyPageTransform(animate, silent) {
    if (!contentEl) return;
    const animClass = animate ? "anim-push" : "anim-none";
    contentEl.className = animClass;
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
    const anim = currentCfg ? currentCfg.pageTurnAnimation || "push" : "push";
    if (anim === "none" || anim === "push") {
      pageIndex = targetPage;
      applyPageTransform(anim === "push", false);
      return;
    }

    const origPage = pageIndex;
    const snapshotPage = dir > 0 ? origPage : targetPage;
    const dom = setupTurnOverlay(anim, snapshotPage);
    if (!dom) {
      pageIndex = targetPage;
      applyPageTransform(true, false);
      return;
    }

    if (dir > 0) {
      pageIndex = targetPage;
      applyPageTransform(false, true);
    }
    renderTurnOverlayProgress(dom, dir, 0);
    animateTurnTransition(anim, dom, dir, 0, 1, true, () => {
      pageIndex = targetPage;
      applyPageTransform(false, false);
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
    root.setProperty("--reader-accent", cfg.accentHex || "#FF7F00");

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
      applyPageTransform(false, silent);
    } else {
      window.scrollTo(0, Math.max(0, window.scrollY + rect.top - 48));
      if (!silent) notifyPosition();
    }
  }

  function goToAnchorInternal(locator, silent) {
    if (!locator) {
      pageIndex = 0;
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        applyPageTransform(false, silent);
      } else {
        window.scrollTo(0, 0);
        if (!silent) notifyPosition();
      }
      return;
    }
    if (locator === "__LAST__") {
      pageIndex = Math.max(0, pageTotal - 1);
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        applyPageTransform(false, silent);
      } else {
        const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
        window.scrollTo(0, maxScroll);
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
    applyPageTransform(false, silent);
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
    dragMode = null;
    dragAxisLocked = false;
    dragIsHorizontal = false;
    turnDom = null;
    dragProgress = 0;
  }

  function setupListeners() {
    document.addEventListener("touchstart", (e) => {
      if (e.touches.length !== 1) {
        resetDragState();
        return;
      }
      touchStartX = e.touches[0].clientX;
      touchStartY = e.touches[0].clientY;
      touchStartTime = Date.now();
      isPointerDown = true;
      dragMode = null;
      dragAxisLocked = false;
      dragIsHorizontal = false;
      dragProgress = 0;
    }, { passive: true });

    document.addEventListener("touchmove", (e) => {
      if (!isPointerDown || e.touches.length !== 1) return;
      if (!currentCfg || currentCfg.readingFlow !== "paginated" || currentCfg.writingMode === "vertical-rl") return;

      const sel = window.getSelection();
      if (sel && !sel.isCollapsed && sel.toString().trim().length > 0) {
        return;
      }

      const dx = e.touches[0].clientX - touchStartX;
      const dy = e.touches[0].clientY - touchStartY;
      if (!dragAxisLocked) {
        if (Math.abs(dx) < 8 && Math.abs(dy) < 8) return;
        dragAxisLocked = true;
        dragIsHorizontal = Math.abs(dx) > Math.abs(dy) * 1.1;
        if (!dragIsHorizontal) return;
      }
      if (!dragIsHorizontal) return;

      const dir = dx < 0 ? 1 : -1;
      const targetPage = pageIndex + dir;
      if (!dragMode) {
        dragAnimKind = currentCfg.pageTurnAnimation || "push";
        dragOrigPage = pageIndex;
        dragTargetPage = targetPage;
        dragDir = dir;
        dragMode = "hscroll";
        if (targetPage >= 0 && targetPage < pageTotal && (dragAnimKind === "curl" || dragAnimKind === "slide")) {
          cancelOngoingAnimation();
          const snapshotPage = dir > 0 ? dragOrigPage : dragTargetPage;
          turnDom = setupTurnOverlay(dragAnimKind, snapshotPage);
          if (dir > 0) {
            pageIndex = dragTargetPage;
            applyPageTransform(false, true);
          }
        }
      }

      if (dragTargetPage < 0 || dragTargetPage >= pageTotal) {
        // Gentle edge resistance at chapter boundary
        if (dragAnimKind !== "none") {
          contentEl.className = "anim-none";
          const damped = Math.max(-42, Math.min(42, dx * 0.28));
          contentEl.style.transform = "translate3d(" + (-Math.round(dragOrigPage * stridePx) + damped) + "px, 0, 0)";
        }
        return;
      }

      if (dragAnimKind === "push") {
        contentEl.className = "anim-none";
        const clampedDx = dragDir > 0 ? Math.min(0, dx) : Math.max(0, dx);
        const tx = -Math.round(dragOrigPage * stridePx) + clampedDx;
        contentEl.style.transform = "translate3d(" + tx.toFixed(1) + "px, 0, 0)";
      } else if (turnDom) {
        const directedDx = dragDir > 0 ? Math.max(0, -dx) : Math.max(0, dx);
        dragProgress = Math.max(0, Math.min(1, directedDx / Math.max(1, clipWidthPx)));
        renderTurnOverlayProgress(turnDom, dragDir, dragProgress);
      }
    }, { passive: true });

    document.addEventListener("touchend", (e) => {
      if (!e.changedTouches || e.changedTouches.length !== 1) {
        resetDragState();
        return;
      }
      const dx = e.changedTouches[0].clientX - touchStartX;
      const dy = e.changedTouches[0].clientY - touchStartY;
      const dt = Date.now() - touchStartTime;
      const hadHDrag = dragMode === "hscroll";
      const curDom = turnDom;
      const curAnim = dragAnimKind;
      const curOrig = dragOrigPage;
      const curTarget = dragTargetPage;
      const curDir = dragDir;
      const curProgress = dragProgress;
      resetDragState();

      const sel = window.getSelection();
      if (sel && !sel.isCollapsed && sel.toString().trim().length > 0) {
        return;
      }

      const paginated = currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl";
      if (paginated && (hadHDrag || (Math.abs(dx) > 32 && Math.abs(dx) > Math.abs(dy) * 1.15 && dt < 1200))) {
        const dir = hadHDrag ? curDir : (dx < 0 ? 1 : -1);
        const committed = Math.abs(dx) > 36 || (dt < 260 && Math.abs(dx) > 16);
        const boundaryPage = hadHDrag ? curTarget : (pageIndex + dir);

        if (boundaryPage < 0 || boundaryPage >= pageTotal) {
          if (hadHDrag && curOrig >= 0) {
            pageIndex = curOrig;
            applyPageTransform(true, true);
          }
          if (committed) {
            callNative("onChapterBoundary", dir);
          }
          return;
        }

        if (hadHDrag && curDom) {
          const domRef = curDom;
          if (committed) {
            animateTurnTransition(curAnim, domRef, curDir, curProgress, 1, true, () => {
              pageIndex = curTarget;
              applyPageTransform(false, false);
            });
          } else {
            animateTurnTransition(curAnim, domRef, curDir, curProgress, 0, false, () => {
              pageIndex = curOrig;
              applyPageTransform(false, true);
            });
          }
          return;
        }

        if (committed) {
          if (hadHDrag && curAnim === "push") {
            pageIndex = curTarget;
            applyPageTransform(true, false);
          } else if (hadHDrag) {
            pageIndex = curOrig;
            turnPaginatedPage(dir);
          } else {
            turnPaginatedPage(dir);
          }
        } else if (hadHDrag) {
          pageIndex = curOrig;
          applyPageTransform(true, true);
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
        const nx = e.changedTouches[0].clientX / Math.max(1, window.innerWidth);
        const ny = e.changedTouches[0].clientY / Math.max(1, window.innerHeight);
        callNative("onTap", nx, ny);
      }
    }, { passive: true });

    document.addEventListener("touchcancel", () => {
      if (dragMode === "hscroll") {
        clearTurnOverlay();
        pageIndex = Math.max(0, Math.min(pageTotal - 1, dragOrigPage));
        applyPageTransform(false, true);
      }
      resetDragState();
    }, { passive: true });

    document.addEventListener("click", (e) => {
      const link = e.target && e.target.closest ? e.target.closest("a[href]") : null;
      if (!link) return;
      const rawHref = link.getAttribute("href") || "";
      if (rawHref.startsWith("#")) {
        e.preventDefault();
        const id = decodeURIComponent(rawHref.slice(1));
        const target = document.getElementById(id);
        if (target) {
          const epubType = (target.getAttribute("epub:type") || link.getAttribute("epub:type") || "").toLowerCase();
          const cls = ((link.getAttribute("class") || "") + " " + (target.getAttribute("class") || "")).toLowerCase();
          const hasInlineIcon = !!link.querySelector("img.reader-inline-img, svg.reader-inline-img");
          const isFootnoteId = /(?:^|[_-])(?:fn|ftn|note|zhushi|endnote|footnote)/i.test(id);
          const text = (target.innerText || "").trim();
          if (
            (epubType.includes("footnote") ||
              epubType.includes("noteref") ||
              cls.includes("footnote") ||
              cls.includes("noteref") ||
              cls.includes("note") ||
              !!target.closest("aside") ||
              !!link.closest("sup, sub") ||
              (hasInlineIcon && text.length <= 2000) ||
              (isFootnoteId && text.length <= 2000)) &&
            text.length > 0
          ) {
            callNative("onFootnoteTap", (link.innerText || "").trim(), text);
            return;
          }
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
      selectionTimer = setTimeout(() => {
        const sel = window.getSelection();
        const has = !!(sel && !sel.isCollapsed && sel.toString().trim().length > 0);
        callNative("onSelectionChanged", has);
      }, 150);
    });

    let scrollTimer = null;
    window.addEventListener("scroll", () => {
      if (currentCfg && currentCfg.readingFlow === "scrolled") {
        if (scrollTimer) clearTimeout(scrollTimer);
        scrollTimer = setTimeout(notifyPosition, 150);
      }
    }, { passive: true });

    window.addEventListener("resize", () => {
      recalcLayout(true, false);
    });

    if (document.fonts && document.fonts.ready) {
      document.fonts.ready.then(() => {
        if (currentCfg) recalcLayout(true, false);
      });
    }
    const imgs = contentEl ? contentEl.querySelectorAll("img") : [];
    for (const img of imgs) {
      if (!img.complete) {
        img.addEventListener("load", () => {
          classifyImages();
          if (mediaRelayoutTimer) clearTimeout(mediaRelayoutTimer);
          mediaRelayoutTimer = setTimeout(() => {
            if (currentCfg) recalcLayout(true, false);
          }, 80);
        }, { once: true });
      }
    }
  }

  window.ReaderBridge = {
    initChapter(configJson, notesJson, anchor, searchQuery, ttsSnippet, ttsAutoFollow) {
      lastTtsNormIdx = 0;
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
      applyPageTransform(false, false);
    },

    goToFraction(frac) {
      recalcLayout(false, true);
      const clamped = Math.max(0, Math.min(1, Number(frac) || 0));
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        pageIndex = Math.round(clamped * Math.max(0, pageTotal - 1));
        applyPageTransform(false, false);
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
      callNative("onSelectionChanged", false);
    },

    clearTtsHighlight() {
      clearMarks("reader-tts-active");
    },

    highlightTtsText(snippet, autoFollow) {
      highlightTtsInternal(snippet, autoFollow, false);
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
