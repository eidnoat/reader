/**
 * Icon geometry shared by the word card and the vocabulary page.
 *
 * Drawn as path data and built with `createElementNS`: parsing markup into an
 * SVG element leaves some engines with HTML-namespaced children that paint
 * nothing. Everything inherits `currentColor`, so muted / accent / green / red
 * states apply exactly as they do to the native SF Symbols these mirror.
 *
 * Published on `globalThis`. The content script loads this file directly; the
 * vocabulary page imports ./icons.page.js, which re-exports the same global.
 */

const SVG_NS = "http://www.w3.org/2000/svg";

/**
 * Icon geometry, drawn as plain path data at 24x24.
 *
 * Declared as data rather than markup and built with `createElementNS`: parsing
 * a string into an SVG element (`innerHTML`) leaves the children in the HTML
 * namespace in some engines, which paints nothing. Everything inherits
 * `currentColor`, so the muted / accent / green / red states apply as they do
 * to the native symbols.
 */
const ICONS = {
  // SF Symbols `speaker.wave.2`: a cone with two arcs.
  speaker: [
    {
      d: "M4 9.5h3.2L12 5.5v13L7.2 14.5H4a1 1 0 0 1-1-1v-3a1 1 0 0 1 1-1z",
      stroke: true,
    },
    { d: "M15.4 9.2a4 4 0 0 1 0 5.6M17.8 6.8a7.4 7.4 0 0 1 0 10.4", stroke: true, cap: true },
  ],
  // SF Symbols `waveform`: the runtime-level symbol the reader uses beside the
  // phonetic. Not a speaker -- a speaker reads as "play", which is the separate
  // button.
  waveform: [
    { d: "M3.2 12h1.1", stroke: true, cap: true },
    { d: "M6.4 9.2v5.6", stroke: true, cap: true },
    { d: "M9.6 6.4v11.2", stroke: true, cap: true },
    { d: "M12.8 8.4v7.2", stroke: true, cap: true },
    { d: "M16 5.6v12.8", stroke: true, cap: true },
    { d: "M19.2 9.2v5.6", stroke: true, cap: true },
  ],
  // `star`.
  star: [
    {
      d: "M12 3.6l2.6 5.3 5.9.9-4.3 4.1 1 5.8-5.2-2.8-5.2 2.8 1-5.8L3.5 9.8l5.9-.9z",
      stroke: true,
      join: true,
    },
  ],
  // `star.fill`.
  starFilled: [
    {
      d: "M12 3.6l2.6 5.3 5.9.9-4.3 4.1 1 5.8-5.2-2.8-5.2 2.8 1-5.8L3.5 9.8l5.9-.9z",
      stroke: true,
      join: true,
      fill: true,
    },
  ],
  // `checkmark.circle`: outline plus tick.
  checkCircle: [
    { d: "M20.6 12a8.6 8.6 0 1 1-17.2 0 8.6 8.6 0 0 1 17.2 0z", stroke: true },
    { d: "M8.4 12.2l2.6 2.5 4.7-4.9", stroke: true, cap: true, join: true },
  ],
  // `checkmark.circle.fill`: solid disc with a punched-out tick.
  checkCircleFilled: [
    { d: "M20.6 12a8.6 8.6 0 1 1-17.2 0 8.6 8.6 0 0 1 17.2 0z", fill: true },
    { d: "M8.4 12.2l2.6 2.5 4.7-4.9", stroke: true, cap: true, join: true, cut: true },
  ],
  // `trash`: lid, body, two ribs.
  trash: [
    { d: "M5.4 7.2h13.2", stroke: true, cap: true },
    { d: "M9.4 7.2V5.4h5.2v1.8", stroke: true, join: true },
    { d: "M7.2 7.2l.8 11.2h8l.8-11.2", stroke: true, join: true },
    { d: "M10.6 10.4v4.6M13.4 10.4v4.6", stroke: true, cap: true },
  ],
};

/** A 16px icon node; `name` picks from the table above. */
function icon(name) {
  const svg = document.createElementNS(SVG_NS, "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("width", "16");
  svg.setAttribute("height", "16");
  svg.setAttribute("aria-hidden", "true");
  svg.setAttribute("focusable", "false");
  svg.style.display = "block";

  for (const shape of ICONS[name] || []) {
    const path = document.createElementNS(SVG_NS, "path");
    path.setAttribute("d", shape.d);
    if (shape.fill) path.setAttribute("fill", "currentColor");
    else path.setAttribute("fill", "none");
    if (shape.stroke) {
      path.setAttribute("stroke", shape.cut ? "var(--icon-cut, #fff)" : "currentColor");
      path.setAttribute("stroke-width", shape.cut ? "2.4" : "1.5");
    }
    if (shape.cap) path.setAttribute("stroke-linecap", "round");
    if (shape.join) path.setAttribute("stroke-linejoin", "round");
    svg.append(path);
  }
  return svg;
}

// A classic script, so no `export`: an export statement here is a SyntaxError
// that would abort the whole file in the content-script context. The page reads
// the same global through a tiny module wrapper (icons.page.js).
globalThis.ReaderVocabIcons = { icon };

