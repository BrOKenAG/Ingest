import assert from "node:assert/strict";
import worker from "../Scripts/diagnostics.mjs";
const report = "Ingest 1.2.3 (8) / macOS 15.2.1\n2026-12-18T02:00:00Z quark FFFFFFFF loginRequired 31001";
const mails = [];
const env = {LIMIT:{limit: async () => ({success:true})}, EMAIL:{send: async m => mails.push(m)}};
async function post(body, headers={}) {
  const request = new Request("https://example.invalid/v1/report", {method:"POST",body,
    headers:{"Content-Type":"text/plain; charset=utf-8","Content-Length":String(Buffer.byteLength(body)), ...headers}});
  return (await worker.fetch(request,env)).status;
}
assert.equal(await post(report),202);
assert.equal(mails[0].text,report);
assert.equal(mails[0].to,"rickyo.13ag+Ingest@gmail.com");
assert.equal(await post(report+"\nCookie: private"),400);
assert.equal(await post(report,{Origin:"https://example.org"}),415);
assert.equal(await post("a".repeat(20001)),413);
env.EMAIL.send = async () => {throw Error("failed")};
assert.equal(await post(report),502);
env.LIMIT.limit = async () => ({success:false});
assert.equal(await post(report),429);
assert.equal(mails.length,1);
console.log("日志校验、固定收件地址、限流和发信失败测试通过");
