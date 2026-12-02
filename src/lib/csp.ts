/**
 * Tarayıcıya hangi kaynaklara güveneceğini söyler (CSP).
 * Betikler yalnızca bu isteğe özel tek seferlik şifreyle (nonce) çalışır;
 * sayfaya sızdırılmış satır içi betik çalışmaz.
 */
export function buildCsp(nonce: string, isDev: boolean) {
  return [
    "default-src 'self'",
    `script-src 'self' 'nonce-${nonce}' 'strict-dynamic'${isDev ? " 'unsafe-eval'" : ""}`,
    // React satır içi stil özniteliği yazar; stil betik çalıştıramaz.
    "style-src 'self' 'unsafe-inline'",
    "img-src 'self' blob: data:",
    "font-src 'self'",
    "connect-src 'self'",
    "object-src 'none'",
    "base-uri 'self'",
    "form-action 'self'",
    "frame-ancestors 'none'",
  ].join("; ");
}

/** Her istek için tahmin edilemez, tek seferlik değer. */
export const newNonce = () =>
  btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(18))));
