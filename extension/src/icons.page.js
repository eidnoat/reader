/**
 * Module view of the shared icon table.
 *
 * `icons.js` is a classic script (content scripts cannot use `export`), so the
 * page imports this wrapper instead of duplicating the geometry.
 */
import "./icons.js";

export const { icon } = globalThis.ReaderVocabIcons;
