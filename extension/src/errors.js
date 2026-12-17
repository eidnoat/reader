/**
 * Readable text for anything thrown or rejected.
 *
 * `String(new DOMException(...))` yields "[object DOMException]", which is what
 * made a real failure show up in the console as an unreadable blob. Chrome's
 * runtime errors are `Error`s, but IndexedDB and fetch reject with
 * `DOMException`, so both shapes are handled here.
 */
export function describeError(error) {
  if (!error) return "unknown error";
  if (typeof error === "string") return error;
  const name = error.name && error.name !== "Error" ? error.name : "";
  if (error.message) return name ? `${name}: ${error.message}` : error.message;
  try {
    const text = String(error);
    return text === "[object Object]" ? JSON.stringify(error) : text;
  } catch {
    return "unknown error";
  }
}
