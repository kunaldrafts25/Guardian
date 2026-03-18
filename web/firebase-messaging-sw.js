const nearbyHelpType = 'nearby_help';

self.addEventListener('notificationclick', (event) => {
  if (event.notification.data?.type !== nearbyHelpType) return;
  event.stopImmediatePropagation();
  event.notification.close();
  // Loading the route directly also works when another Guardian tab is open.
  event.waitUntil(self.clients.openWindow(new URL('/#/nearby-help', self.location.origin).href));
});

importScripts('https://www.gstatic.com/firebasejs/10.14.1/firebase-app-compat.js');
importScripts('https://www.gstatic.com/firebasejs/10.14.1/firebase-messaging-compat.js');
importScripts('/__/firebase/init.js');

firebase.messaging().onBackgroundMessage(({data}) => {
  const expiresAt = Number(data?.expiresAt);
  if (data?.type !== nearbyHelpType || !Number.isFinite(expiresAt) || expiresAt <= Date.now()) return;
  return self.registration.showNotification('Nearby help requested', {
    body: 'Open Guardian if you can safely help.',
    icon: '/icons/Icon-192.png',
    data: {type: nearbyHelpType},
  });
});
