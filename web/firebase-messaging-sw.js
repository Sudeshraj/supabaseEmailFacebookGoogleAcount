// firebase-messaging-sw.js
importScripts('https://www.gstatic.com/firebasejs/10.8.0/firebase-app-compat.js');
importScripts('https://www.gstatic.com/firebasejs/10.8.0/firebase-messaging-compat.js');

// ============================================================
// 1. FIREBASE CONFIGURATION
// ============================================================
const firebaseConfig = {
  apiKey: "AIzaSyAnllE8MwHPRHDlEjo50_fMrzwyxNlvq-c",
  authDomain: "saloonf-ba359.firebaseapp.com",
  projectId: "saloonf-ba359",
  storageBucket: "saloonf-ba359.firebasestorage.app",
  messagingSenderId: "624521405165",
  appId: "1:624521405165:web:09323a1025f02b668262e4",
  measurementId: "G-925VW9Z44F"
};

// ============================================================
// 2. INITIALIZE FIREBASE
// ============================================================
firebase.initializeApp(firebaseConfig);
const messaging = firebase.messaging();

// ============================================================
// 3. HANDLE BACKGROUND MESSAGES
// ============================================================
// If the FCM payload has a `notification` block, the browser/FCM SDK
// ALREADY shows the notification automatically. Calling
// showNotification() again would produce a duplicate. So we only
// show it manually for data-only messages.
messaging.onBackgroundMessage((payload) => {
  console.log('📩 Background message received:', payload);

  if (payload.notification) {
    // Auto-displayed by FCM - nothing more to do.
    return;
  }

  const data = payload.data || {};
  const notificationTitle = data.title || 'New Notification';
  const notificationOptions = {
    body: data.body || 'You have a new notification',
    icon: '/favicon.png',
    badge: '/icons/Icon-192.png',
    data: data,
    vibrate: [200, 100, 200],
    requireInteraction: true,
    tag: data.notificationId || 'default',
    renotify: false,
  };

  return self.registration.showNotification(notificationTitle, notificationOptions);
});

// ============================================================
// 4. HANDLE NOTIFICATION CLICK
// ============================================================
self.addEventListener('notificationclick', (event) => {
  console.log('🔔 Notification clicked:', event.notification);

  event.notification.close();

  // For notification-block messages sent by FCM, click data may live in
  // FCM_MSG; fall back safely.
  const raw = event.notification.data || {};
  const data = raw.FCM_MSG && raw.FCM_MSG.data ? raw.FCM_MSG.data : raw;
  const fcmLink =
    raw.FCM_MSG && raw.FCM_MSG.notification
      ? raw.FCM_MSG.notification.click_action
      : null;

  const target = data.click_action || data.url || fcmLink || '/';
  const url = new URL(target, self.location.origin).href;

  event.waitUntil(
    clients
      .matchAll({ type: 'window', includeUncontrolled: true })
      .then((clientList) => {
        for (const client of clientList) {
          if ('focus' in client && client.url.startsWith(self.location.origin)) {
            if ('navigate' in client && client.url !== url) {
              return client.navigate(url).then((c) => c && c.focus());
            }
            return client.focus();
          }
        }
        if (clients.openWindow) {
          return clients.openWindow(url);
        }
      })
  );
});

// ============================================================
// 5. MESSAGES FROM THE PAGE (token helpers)
// ============================================================
self.addEventListener('message', (event) => {
  if (!event.data) return;

  if (event.data.type === 'GET_TOKEN') {
    messaging
      .getToken({
        vapidKey:
          'BFj7Eoc2BRmQQrXHBFvWXjcmeb3seAyHmOpVZEOLpKTpwbelZoo5tqci-o7KR-sr0hgO9yIYDRV1KP88vhV0l6k',
      })
      .then((token) => {
        if (event.ports && event.ports.length > 0) {
          event.ports[0].postMessage({ token: token });
        }
      })
      .catch((error) => {
        console.error('Error getting token:', error);
        if (event.ports && event.ports.length > 0) {
          event.ports[0].postMessage({ error: error.message });
        }
      });
  }

  if (event.data.type === 'TOKEN_REFRESHED') {
    console.log('🔄 Token refreshed in SW, notifying clients');
    self.clients.matchAll().then((clientList) => {
      clientList.forEach((client) => {
        client.postMessage({
          type: 'TOKEN_REFRESHED',
          token: event.data.token,
        });
      });
    });
  }
});

// ============================================================
// 6. SERVICE WORKER LIFECYCLE
// ============================================================
// ✅ FIX: The old install handler used `caches.open(CACHE_NAME)` but
// CACHE_NAME was never defined -> ReferenceError -> install FAILED ->
// this SW never activated -> NO web push notifications.
// Also the cache-first `fetch` handler was removed: offline/PWA
// caching is Flutter's own service worker's job, and intercepting
// every request here broke API calls (Supabase etc.).
self.addEventListener('install', () => {
  console.log('✅ Firebase Messaging SW installed');
  self.skipWaiting();
});

self.addEventListener('activate', (event) => {
  console.log('✅ Firebase Messaging SW activated');
  event.waitUntil(clients.claim());
});

console.log('✅ Firebase Messaging Service Worker loaded');