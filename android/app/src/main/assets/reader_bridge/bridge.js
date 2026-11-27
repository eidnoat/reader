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
  let currentCfg = null;
  let pageIndex = 0;
  let pageTotal = 1;
  let stridePx = 1;
  let colWidthPx = 1;
  let gapPx = 24;
  let activeCols = 1;
  let pendingNotes = [];
  let touchStartX = 0;
  let touchStartY = 0;
  let touchStartTime = 0;
  let selectionTimer = null;
  let mediaRelayoutTimer = null;

  function ensureStage() {
    if (contentEl && clipEl) return;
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
      const cs = window.getComputedStyle(el);
      const rep = map[cs.display];
      if (rep && el.getBoundingClientRect().height > maxHeightPx) {
        el.style.setProperty("display", rep, "important");
      }
    }
  }

  function recalcLayout(preserveOffset, silent) {
    if (!currentCfg || !clipEl || !contentEl) return;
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

      // Leave 6px bottom clip buffer below the multicol container so descenders/subpixel baselines never slice mid-character.
      clipEl.style.position = "fixed";
      clipEl.style.left = leftPx + "px";
      clipEl.style.top = topPx + "px";
      clipEl.style.width = exactClipW + "px";
      clipEl.style.height = (exactClipH + 6) + "px";
      clipEl.style.right = "";
      clipEl.style.bottom = "";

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
      pageTotal = Math.max(1, Math.ceil((isVertical ? document.documentElement.scrollWidth : document.documentElement.scrollHeight) / winH));
      if (!silent) notifyPosition();
    }
  }

  function applyPageTransform(animate, silent) {
    if (!contentEl) return;
    const animClass = "anim-" + (animate && currentCfg ? currentCfg.pageTurnAnimation || "push" : "none");
    contentEl.className = animClass;
    pageIndex = Math.max(0, Math.min(pageIndex, pageTotal - 1));
    const tx = -Math.round(pageIndex * stridePx);
    contentEl.style.transform = "translate3d(" + tx + "px, 0, 0)";
    if (!silent) notifyPosition();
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
      applyPageTransform(false, silent);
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

  function setupListeners() {
    document.addEventListener("touchstart", (e) => {
      if (e.touches.length !== 1) return;
      touchStartX = e.touches[0].clientX;
      touchStartY = e.touches[0].clientY;
      touchStartTime = Date.now();
    }, { passive: true });

    document.addEventListener("touchend", (e) => {
      if (!e.changedTouches || e.changedTouches.length !== 1) return;
      const dx = e.changedTouches[0].clientX - touchStartX;
      const dy = e.changedTouches[0].clientY - touchStartY;
      const dt = Date.now() - touchStartTime;

      const sel = window.getSelection();
      if (sel && !sel.isCollapsed && sel.toString().trim().length > 0) {
        return;
      }

      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        if (Math.abs(dx) > 42 && Math.abs(dx) > Math.abs(dy) * 1.4 && dt < 600) {
          if (dx < 0) window.ReaderBridge.nextPage();
          else window.ReaderBridge.prevPage();
          return;
        }
      }

      if (Math.abs(dx) < 12 && Math.abs(dy) < 12 && dt < 350) {
        const target = e.target;
        if (target && target.closest) {
          const hl = target.closest("mark.reader-hl");
          if (hl && hl.dataset.noteId) {
            callNative("onHighlightTap", hl.dataset.noteId);
            return;
          }
          const img = target.closest("img");
          if (img && img.src) {
            callNative("onImageTap", img.src);
            return;
          }
          const link = target.closest("a[href]");
          if (link) {
            return;
          }
        }
        const nx = e.changedTouches[0].clientX / Math.max(1, window.innerWidth);
        const ny = e.changedTouches[0].clientY / Math.max(1, window.innerHeight);
        callNative("onTap", nx, ny);
      }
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
          const text = (target.innerText || "").trim();
          if (
            (epubType.includes("footnote") || epubType.includes("noteref") || target.closest("aside")) &&
            text.length > 0
          ) {
            callNative("onFootnoteTap", (link.innerText || "注释").trim(), text);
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
          if (mediaRelayoutTimer) clearTimeout(mediaRelayoutTimer);
          mediaRelayoutTimer = setTimeout(() => {
            if (currentCfg) recalcLayout(true, false);
          }, 80);
        }, { once: true });
      }
    }
  }

  window.ReaderBridge = {
    initChapter(configJson, notesJson, anchor, searchQuery) {
      ensureStage();
      const notes = typeof notesJson === "string" ? JSON.parse(notesJson || "[]") : (notesJson || []);
      pendingNotes = notes;
      applySettingsInternal(configJson, false, true);
      goToAnchorInternal(anchor || "", true);
      if (searchQuery) scrollToSearchInternal(searchQuery, true);
      notifyPosition();
    },

    applySettings(configJson) {
      applySettingsInternal(configJson, currentCfg !== null, false);
    },

    nextPage() {
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        if (pageIndex < pageTotal - 1) {
          pageIndex += 1;
          applyPageTransform(true, false);
        } else {
          callNative("onChapterBoundary", 1);
        }
      } else {
        window.scrollBy({ top: window.innerHeight * 0.88, behavior: "smooth" });
      }
    },

    prevPage() {
      if (currentCfg && currentCfg.readingFlow === "paginated" && currentCfg.writingMode !== "vertical-rl") {
        if (pageIndex > 0) {
          pageIndex -= 1;
          applyPageTransform(true, false);
        } else {
          callNative("onChapterBoundary", -1);
        }
      } else {
        window.scrollBy({ top: -window.innerHeight * 0.88, behavior: "smooth" });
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

    clearSelection() {
      const sel = window.getSelection();
      if (sel) sel.removeAllRanges();
      callNative("onSelectionChanged", false);
    },

    clearTtsHighlight() {
      clearMarks("reader-tts-active");
    },

    highlightTtsText(snippet, autoFollow) {
      clearMarks("reader-tts-active");
      if (!snippet || !contentEl) return;
      const nodes = collectTextNodes(contentEl);
      const rawAll = nodes.map((n) => n.nodeValue).join("");
      const lowerAll = rawAll.toLowerCase();
      const target = String(snippet).trim().toLowerCase();
      if (!target) return;
      let idx = lowerAll.indexOf(target);
      let matchLen = target.length;
      if (idx < 0) {
        const probe = target.replace(/\s+/g, " ").slice(0, 16).trim();
        if (probe.length >= 2) {
          idx = lowerAll.indexOf(probe);
          matchLen = probe.length;
        }
      }
      if (idx >= 0) {
        wrapCharRange(idx, idx + matchLen, "reader-tts-active", null);
        if (autoFollow) {
          const hit = contentEl.querySelector("mark.reader-tts-active");
          if (hit) {
            const r = document.createRange();
            r.selectNodeContents(hit);
            jumpToRangeInternal(r, false);
          }
        }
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
