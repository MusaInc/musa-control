// What a Browser panel can genuinely show for a tool call: the http(s) URL the
// agent fetched or navigated to (WebFetch, Playwright/Chrome navigate, MCP
// fetch tools) or the query of a web search. Nothing is inferred beyond the
// tool's own input, so the iPad never shows a page the agent did not open.
const URL_KEYS = ["url", "uri", "href", "link"];

export function webFollow(name, input) {
  const inp = input && typeof input === "object" ? input : {};
  for (const k of URL_KEYS) {
    const v = inp[k];
    if (typeof v === "string" && /^https?:\/\/[^\s]+$/i.test(v.trim())) return { view: "web", url: v.trim().slice(0, 2000) };
  }
  if (/web_?search|search_?web|google_?search/i.test(String(name || ""))) {
    const q = inp.query ?? inp.q ?? inp.search_term;
    if (typeof q === "string" && q.trim()) return { view: "web", query: q.trim().slice(0, 300) };
  }
  return null;
}
