// Cloudflare Worker: read-only, strictly allowlisted edge-cached mirror for BrOKenAG/Ingest-releases.
// Deployed as `ingest-releases-proxy` on custom domain `ingest.bka0313.ccwu.cc`.

const REPO = "BrOKenAG/Ingest-releases";
const PUBLISHER_ID = 43163310;
const TAG_RE = /^v(\d+\.\d+\.\d+)$/;
const FILE_RE = /^(Ingest-\d+\.\d+\.\d+\.dmg|SHA256SUMS\.txt)$/;
const LATEST_TTL = 300; // 5 minutes
const ASSET_TTL = 86400; // 24 hours
const MAX_CACHE_BYTES = 50 * 1024 * 1024;
const USER_AGENT = "Ingest-Releases-Worker";

export default {
  async fetch(request, env, ctx) {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method Not Allowed", {
        status: 405,
        headers: { Allow: "GET, HEAD" },
      });
    }

    const url = new URL(request.url);
    const path = url.pathname;

    if (path === "/latest" || path === "/releases/latest") {
      return handleLatest(request, ctx, `${url.origin}/latest`);
    }

    const match = path.match(/^\/download\/([^/]+)\/([^/]+)$/);
    if (match) {
      const tag = match[1];
      const file = match[2];
      if (!TAG_RE.test(tag) || !FILE_RE.test(file)) {
        return new Response("Not Found", { status: 404 });
      }
      const upstream = `https://github.com/${REPO}/releases/download/${tag}/${file}`;
      return proxyCached(request, ctx, {
        cacheURL: `${url.origin}/download/${tag}/${file}`,
        upstream,
        headers: { "User-Agent": USER_AGENT },
        cacheControl: `public, max-age=3600, s-maxage=${ASSET_TTL}`,
        fallbackContentType: file.endsWith(".dmg")
          ? "application/octet-stream"
          : "text/plain; charset=utf-8",
      });
    }

    return new Response("Not Found", { status: 404 });
  },
};

async function handleLatest(request, ctx, cacheURL) {
  const cache = caches.default;
  const cacheKey = new Request(cacheURL, { method: "GET" });
  const cached = await cache.match(cacheKey);
  if (cached) {
    return request.method === "HEAD"
      ? new Response(null, { status: cached.status, headers: cached.headers })
      : cached;
  }

  // Primary: GitHub REST API (verbatim JSON with author/uploader IDs and asset digest).
  const apiResp = await fetch(`https://api.github.com/repos/${REPO}/releases/latest`, {
    method: "GET",
    headers: {
      Accept: "application/vnd.github+json",
      "X-GitHub-Api-Version": "2022-11-28",
      "User-Agent": USER_AGENT,
    },
  });

  let bodyText = null;
  if (apiResp.status === 200) {
    bodyText = await apiResp.text();
  } else if (apiResp.status === 403 || apiResp.status === 429) {
    // Fallback when shared Workers egress IP hits GitHub's 60 req/hr anonymous REST API limit.
    bodyText = await fetchLatestViaWeb();
  }

  if (!bodyText) {
    return new Response(apiResp.status === 404 ? "Not Found" : "Upstream Error", {
      status: apiResp.status,
      headers: {
        "Cache-Control": "no-store",
        "X-Content-Type-Options": "nosniff",
      },
    });
  }

  const headers = new Headers({
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": `public, max-age=60, s-maxage=${LATEST_TTL}`,
    "X-Content-Type-Options": "nosniff",
  });
  const response = new Response(bodyText, { status: 200, headers });
  ctx.waitUntil(cache.put(cacheKey, response.clone()));
  return request.method === "HEAD"
    ? new Response(null, { status: 200, headers })
    : response;
}

async function fetchLatestViaWeb() {
  const redir = await fetch(`https://github.com/${REPO}/releases/latest`, {
    method: "HEAD",
    headers: { "User-Agent": USER_AGENT },
    redirect: "manual",
  });
  const location = redir.headers.get("Location") || "";
  const tagMatch = location.match(/\/releases\/tag\/(v\d+\.\d+\.\d+)(?:[?#]|$)/);
  if (!tagMatch) return null;
  const tag = tagMatch[1];
  const ver = tag.slice(1);
  const dmgName = `Ingest-${ver}.dmg`;

  const [sumsResp, dmgHead] = await Promise.all([
    fetch(`https://github.com/${REPO}/releases/download/${tag}/SHA256SUMS.txt`, {
      method: "GET",
      headers: { "User-Agent": USER_AGENT },
      redirect: "follow",
    }),
    fetch(`https://github.com/${REPO}/releases/download/${tag}/${dmgName}`, {
      method: "HEAD",
      headers: { "User-Agent": USER_AGENT },
      redirect: "follow",
    }),
  ]);
  if (sumsResp.status !== 200 || dmgHead.status !== 200) return null;

  const sumsText = await sumsResp.text();
  let sha = null;
  for (const line of sumsText.split(/\r?\n/)) {
    const m = line.trim().match(/^([0-9a-fA-F]{64})\s+\*?(.+)$/);
    if (m && m[2].trim() === dmgName) {
      sha = m[1].toLowerCase();
      break;
    }
  }
  const size = Number(dmgHead.headers.get("Content-Length") || "0");
  if (!sha || !Number.isFinite(size) || size <= 0) return null;

  return JSON.stringify({
    tag_name: tag,
    draft: false,
    prerelease: false,
    author: { id: PUBLISHER_ID },
    assets: [
      {
        id: 1,
        name: dmgName,
        size,
        digest: `sha256:${sha}`,
        uploader: { id: PUBLISHER_ID },
      },
    ],
  });
}

async function proxyCached(request, ctx, opts) {
  const cache = caches.default;
  const cacheKey = new Request(opts.cacheURL, { method: "GET" });

  const cached = await cache.match(cacheKey);
  if (cached) {
    return request.method === "HEAD"
      ? new Response(null, { status: cached.status, headers: cached.headers })
      : cached;
  }

  const upstreamResp = await fetch(opts.upstream, {
    method: "GET",
    headers: opts.headers,
    redirect: "follow",
  });

  if (upstreamResp.status !== 200) {
    return new Response(upstreamResp.status === 404 ? "Not Found" : "Upstream Error", {
      status: upstreamResp.status,
      headers: {
        "Cache-Control": "no-store",
        "X-Content-Type-Options": "nosniff",
      },
    });
  }

  const headers = new Headers();
  headers.set("Content-Type", upstreamResp.headers.get("Content-Type") || opts.fallbackContentType);
  headers.set("Cache-Control", opts.cacheControl);
  headers.set("X-Content-Type-Options", "nosniff");
  const contentLength = upstreamResp.headers.get("Content-Length");
  if (contentLength) headers.set("Content-Length", contentLength);
  const etag = upstreamResp.headers.get("ETag");
  if (etag) headers.set("ETag", etag);

  const response = new Response(upstreamResp.body, { status: 200, headers });
  const size = contentLength ? Number(contentLength) : 0;
  if (!Number.isFinite(size) || size <= MAX_CACHE_BYTES) {
    ctx.waitUntil(cache.put(cacheKey, response.clone()));
  }

  return request.method === "HEAD"
    ? new Response(null, { status: 200, headers })
    : response;
}
