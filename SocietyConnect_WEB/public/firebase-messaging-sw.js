/* Background push messages. The Firebase web settings are passed in the registration URL. */
importScripts("https://www.gstatic.com/firebasejs/10.14.1/firebase-app-compat.js");
importScripts("https://www.gstatic.com/firebasejs/10.14.1/firebase-messaging-compat.js");
const params = new URL(self.location).searchParams;
firebase.initializeApp({
  apiKey: params.get("apiKey"), projectId: params.get("projectId"),
  messagingSenderId: params.get("senderId"), appId: params.get("appId"),
});
firebase.messaging();
self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  event.waitUntil(self.clients.openWindow(event.notification.data?.FCM_MSG?.data?.link || "/notifications"));
});
