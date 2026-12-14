// Chrome allows one parser document. Keep it alive while either provider uses it.
let opening, closing, clients = 0;
async function openParser() {
  if (closing) await closing;
  if (!(await chrome.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] })).length) {
    await chrome.offscreen.createDocument({
      url: "companion/reddit.html", reasons: ["DOM_PARSER"],
      justification: "Parse RSS, Atom and Reddit posts without running page scripts.",
    });
  }
}

export async function parseOffscreen(message) {
  clients++;
  try {
    await (opening ??= openParser());
    return await chrome.runtime.sendMessage(message);
  } finally {
    if (--clients === 0) {
      opening = null;
      closing = chrome.offscreen.closeDocument().catch(() => {});
      await closing;
    }
  }
}
