const header = /^Ingest \d{1,5}\.\d{1,5}\.\d{1,5} \(\d{1,10}\) \/ macOS \d{1,3}\.\d{1,3}\.\d{1,3}$/;
const event = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ (app|ytDlp|ffmpeg|douyin|xiaohongshu|youtube|bilibili|instagram|pinterest|vimeo|tiktok|twitter|twitch|facebook|dailymotion|weibo|xigua|wikimedia|quark|baidu|alipan|generic) (-|[A-F0-9]{8}) (launch|queued|started|retry|cancelled|completed|failed|resolving|downloading|verifying|rejectedAddress|loginRequired|invalidSize|installing|installed|checking|current|available|api|transfer)( -?\d{1,19})?$/;

export default {
  async fetch(request, env) {
    const reply = (status, body = "") => new Response(body, { status, headers: { "Cache-Control": "no-store" } });
    if (new URL(request.url).pathname !== "/v1/report") return reply(404);
    if (request.method !== "POST") return reply(405);
    if (request.headers.has("Origin") || !/^text\/plain(; charset=utf-8)?$/i.test(request.headers.get("Content-Type") || "")) return reply(415);
    const size = Number(request.headers.get("Content-Length"));
    if (!size || size > 20000 || request.headers.has("Content-Encoding")) return reply(413);
    const text = await request.text();
    const [version, ...lines] = text.split("\n");
    if (text.length !== size || !header.test(version) || !lines.length || lines.length > 200 ||
        !lines.every(line => event.test(line))) return reply(400);
    const key = request.headers.get("CF-Connecting-IP") || "unknown";
    if (!(await env.LIMIT.limit({key})).success || !(await env.LIMIT.limit({key: "total"})).success) return reply(429);
    const token = env.TELEGRAM_BOT_TOKEN;
    const chatId = env.TELEGRAM_CHAT_ID;
    if (!token || !chatId || !/^\d{5,20}:[A-Za-z0-9_-]{10,128}$/.test(token)) return reply(502, "E_CONFIG");
    const base = `https://api.telegram.org/bot${token}`;
    const message = "[Ingest] 诊断日志\n" + text;
    try {
      let response;
      if (message.length <= 4096) {
        response = await fetch(`${base}/sendMessage`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ chat_id: chatId, text: message, disable_web_page_preview: true }),
          signal: AbortSignal.timeout(10000),
        });
      } else {
        const form = new FormData();
        form.set("chat_id", String(chatId));
        form.set("caption", "[Ingest] 诊断日志 " + version);
        form.set("document", new File([text], "ingest-diagnostics.txt", { type: "text/plain; charset=utf-8" }));
        response = await fetch(`${base}/sendDocument`, {
          method: "POST",
          body: form,
          signal: AbortSignal.timeout(10000),
        });
      }
      if (!response.ok) return reply(502, "E_DELIVERY");
      return reply(202, "accepted");
    } catch {
      return reply(502, "E_DELIVERY");
    }
  },
};
