// Service worker HRIS (Sprint 6, FR-08).
//
// Strategi cache — sengaja sempit demi keamanan data pribadi:
// - Precache HANYA halaman offline, manifest, dan ikon (tanpa data user).
// - Navigasi halaman (HTML terautentikasi dan publik /lowongan
//   Sprint 14): network-first, TIDAK PERNAH disimpan ke cache; bila
//   jaringan gagal, tampilkan halaman offline.
// - Aset statis (/assets/, /images/, favicon): stale-while-revalidate.
// - Request lain (POST, upload, LiveView, data pribadi): langsung ke
//   jaringan, tidak di-cache. Check-in offline TIDAK didukung — antrean
//   offline menunggu jawaban cek sinyal pabrik (OI-12).
const CACHE = "hris-shell-v1";
const PRECACHE = [
  "/offline",
  "/manifest.webmanifest",
  "/images/icons/icon-192.png",
  "/images/icons/icon-512.png",
  "/images/icons/icon-maskable-512.png",
  "/images/icons/apple-touch-icon.png",
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches.open(CACHE).then((cache) => cache.addAll(PRECACHE)).then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) => Promise.all(keys.filter((key) => key !== CACHE).map((key) => caches.delete(key))))
      .then(() => self.clients.claim())
  );
});

function isStaticAsset(url) {
  return (
    url.pathname.startsWith("/assets/") ||
    url.pathname.startsWith("/images/") ||
    url.pathname === "/favicon.ico"
  );
}

self.addEventListener("fetch", (event) => {
  const { request } = event;
  if (request.method !== "GET") return;

  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return;

  if (request.mode === "navigate") {
    // HTML terautentikasi tidak pernah di-cache.
    event.respondWith(fetch(request).catch(() => caches.match("/offline")));
    return;
  }

  if (isStaticAsset(url)) {
    event.respondWith(
      caches.match(request).then((cached) => {
        const network = fetch(request)
          .then((response) => {
            if (response.ok) {
              const copy = response.clone();
              caches.open(CACHE).then((cache) => cache.put(request, copy));
            }
            return response;
          })
          .catch(() => cached);
        return cached || network;
      })
    );
  }
  // Selain itu: biarkan browser mengambil dari jaringan seperti biasa.
});
