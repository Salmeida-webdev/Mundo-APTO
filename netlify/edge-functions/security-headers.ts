const SUPABASE_ORIGIN = "https://ecxkijhflxudevtlppai.supabase.co";
const SUPABASE_SDK = "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.119.0/dist/umd/supabase.js";
const CLIENT_SCRIPT_TAG = /<script\b[^>]*\bsrc\s*=\s*(?:"\/client\.js(?:\?[^"]*)?"|'\/client\.js(?:\?[^']*)?')[^>]*>/gi;

export function buildContentSecurityPolicy(nonce) {
  return [
    "default-src 'self'",
    "base-uri 'self'",
    "object-src 'none'",
    "frame-ancestors 'none'",
    "form-action 'self'",
    "script-src 'nonce-" + nonce + "' 'strict-dynamic' " + SUPABASE_SDK,
    "style-src 'self' 'unsafe-inline'",
    "img-src 'self' data: blob:",
    "font-src 'self' data:",
    "connect-src 'self' " + SUPABASE_ORIGIN + " wss://ecxkijhflxudevtlppai.supabase.co",
    "upgrade-insecure-requests"
  ].join("; ");
}

export function addClientNonce(html, nonce) {
  const matches = html.match(CLIENT_SCRIPT_TAG) || [];
  if (matches.length !== 1) return null;

  return html.replace(CLIENT_SCRIPT_TAG, function (tag) {
    return tag.replace(/^<script\b/i, '<script nonce="' + nonce + '"');
  });
}

export default async function securityHeaders(request, context) {
  const response = await context.next();
  const contentType = response.headers.get("content-type") || "";

  if (request.method !== "GET" || !response.ok || !/text\/html/i.test(contentType)) {
    return response;
  }

  const html = await response.text();
  const nonceBytes = new Uint8Array(16);
  crypto.getRandomValues(nonceBytes);
  const nonce = btoa(String.fromCharCode(...nonceBytes));
  const htmlWithNonce = addClientNonce(html, nonce);

  if (htmlWithNonce === null) {
    return new Response("Não foi possível aplicar a política de segurança.", {
      status: 500,
      headers: {
        "content-type": "text/plain; charset=utf-8",
        "cache-control": "no-store",
        "x-content-type-options": "nosniff"
      }
    });
  }

  const headers = new Headers(response.headers);
  headers.set("Content-Security-Policy", buildContentSecurityPolicy(nonce));
  headers.set("Cache-Control", "no-store");
  ["content-length", "content-encoding", "etag", "last-modified", "content-md5"]
    .forEach(function (name) { headers.delete(name); });

  return new Response(htmlWithNonce, {
    status: response.status,
    statusText: response.statusText,
    headers
  });
}

export const config = {
  path: ["/", "/index.html"],
  method: "GET"
};
