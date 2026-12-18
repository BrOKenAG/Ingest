import assert from "node:assert/strict";
import worker from "../Scripts/diagnostics.mjs";

const header = "Ingest 1.3.0 (9) / macOS 15.2.1";
const line = "2026-12-18T02:00:00Z quark FFFFFFFF loginRequired 31001";
const report = `${header}\n${line}`;
const longReport = `${header}\n${Array.from({ length: 100 }, () => line).join("\n")}`;

const calls = [];
let nextResponse = async () => new Response(JSON.stringify({ ok: true }), { status: 200 });
globalThis.fetch = async (url, init) => {
  calls.push({ url: String(url), init });
  return nextResponse();
};

const env = {
  LIMIT: { limit: async () => ({ success: true }) },
  TELEGRAM_BOT_TOKEN: "123456:TEST_TOKEN",
  TELEGRAM_CHAT_ID: "987654321",
};

async function post(body, headers = {}) {
  const request = new Request("https://example.invalid/v1/report", {
    method: "POST",
    body,
    headers: {
      "Content-Type": "text/plain; charset=utf-8",
      "Content-Length": String(Buffer.byteLength(body)),
      ...headers,
    },
  });
  return worker.fetch(request, env);
}

// 短日志走 sendMessage
let res = await post(report);
assert.equal(res.status, 202);
assert.equal(await res.text(), "accepted");
assert.equal(calls.length, 1);
assert.equal(calls[0].url, "https://api.telegram.org/bot123456:TEST_TOKEN/sendMessage");
const payload = JSON.parse(calls[0].init.body);
assert.equal(payload.chat_id, "987654321");
assert.equal(payload.text, "[Ingest] 诊断日志\n" + report);

// 超过 4096 字符走 sendDocument
res = await post(longReport);
assert.equal(res.status, 202);
assert.equal(calls.length, 2);
assert.equal(calls[1].url, "https://api.telegram.org/bot123456:TEST_TOKEN/sendDocument");
assert.equal(calls[1].init.body.get("chat_id"), "987654321");
assert.equal(calls[1].init.body.get("caption"), "[Ingest] 诊断日志 " + header);
assert.equal(await calls[1].init.body.get("document").text(), longReport);

// 格式与请求头校验
assert.equal((await post(report + "\nCookie: private")).status, 400);
assert.equal((await post(report, { Origin: "https://example.org" })).status, 415);
assert.equal((await post("a".repeat(20001))).status, 413);

// Telegram 返回错误时不泄露 token
nextResponse = async () => new Response("bad gateway", { status: 500 });
res = await post(report);
assert.equal(res.status, 502);
assert.equal(await res.text(), "E_DELIVERY");

// 网络异常
nextResponse = async () => { throw new Error("network"); };
assert.equal((await post(report)).status, 502);

// 缺少环境变量
const badEnv = await worker.fetch(
  new Request("https://example.invalid/v1/report", {
    method: "POST",
    body: report,
    headers: { "Content-Type": "text/plain; charset=utf-8", "Content-Length": String(Buffer.byteLength(report)) },
  }),
  { LIMIT: env.LIMIT }
);
assert.equal(badEnv.status, 502);
assert.equal(await badEnv.text(), "E_CONFIG");

// 限流
env.LIMIT.limit = async () => ({ success: false });
assert.equal((await post(report)).status, 429);
assert.equal(calls.length, 4);

console.log("日志校验、Telegram 文本/附件投递、限流和异常测试通过");
