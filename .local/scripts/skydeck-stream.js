// Parsing for SkyDeck's /conversations/streaming/ replies, shared by skydeck-proxy and sdai.

// Index just past the object opening at `start`, or -1 while it is still incomplete.
function balancedEnd(text, start) {
  let depth = 0;
  // JSON-string-aware: raw braces inside string values (regex patterns, LaTeX
  // source, code snippets - all common in tool-call arguments) don't affect
  // nesting depth here, only unescaped structural braces outside a string do.
  let inString = false;
  let escaped = false;
  for (let i = start; i < text.length; i++) {
    const ch = text[i];
    if (inString) {
      if (escaped) escaped = false;
      else if (ch === '\\') escaped = true;
      else if (ch === '"') inString = false;
      continue;
    }
    if (ch === '"') inString = true;
    else if (ch === '{') depth++;
    else if (ch === '}') {
      depth--;
      if (depth === 0) return i + 1;
    }
  }
  return -1;
}

// SkyDeck streams {"chunks":...} objects while generating, but returns the stored reply as
// bare text when generation finished before the stream request arrived.
function makeStreamParser(onDelta) {
  const MARKER = '{"chunks"';
  let buf = '';
  let isJson = null;
  return {
    push(text) {
      buf += text;
      if (isJson === null) {
        if (buf.length < MARKER.length && MARKER.startsWith(buf)) return;
        isJson = buf.startsWith(MARKER);
      }
      if (!isJson) {
        onDelta(buf);
        buf = '';
        return;
      }
      for (let end; buf.startsWith('{') && (end = balancedEnd(buf, 0)) !== -1; buf = buf.slice(end).trimStart()) {
        const { chunks } = JSON.parse(buf.slice(0, end));
        if (chunks) onDelta(chunks);
      }
    },
    end() {
      if (isJson === null && buf) onDelta(buf);
    },
  };
}

module.exports = { balancedEnd, makeStreamParser };
