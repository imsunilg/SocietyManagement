import { api } from "./api.js";

const config = {
  apiKey: import.meta.env.VITE_FIREBASE_API_KEY,
  projectId: import.meta.env.VITE_FIREBASE_PROJECT_ID,
  messagingSenderId: import.meta.env.VITE_FIREBASE_SENDER_ID,
  appId: import.meta.env.VITE_FIREBASE_APP_ID,
};
const vapidKey = import.meta.env.VITE_FIREBASE_VAPID_KEY;

export const pushConfigured = Boolean(config.apiKey && config.projectId && config.appId && vapidKey);

/** Asks permission, registers this browser with Firebase and stores the device token. */
export async function enablePush() {
  if (!pushConfigured) throw new Error("Push notifications are not configured for this installation.");
  if (!("Notification" in window) || !("serviceWorker" in navigator)) throw new Error("This browser does not support push notifications.");
  if ((await Notification.requestPermission()) !== "granted") throw new Error("Notification permission was not granted.");
  const [{ initializeApp }, { getMessaging, getToken, onMessage }] = await Promise.all([import("firebase/app"), import("firebase/messaging")]);
  const params = new URLSearchParams({ apiKey: config.apiKey, projectId: config.projectId, senderId: config.messagingSenderId, appId: config.appId });
  const registration = await navigator.serviceWorker.register(`/firebase-messaging-sw.js?${params}`);
  const messaging = getMessaging(initializeApp(config));
  const token = await getToken(messaging, { vapidKey, serviceWorkerRegistration: registration });
  await api.post("/devices/", { token, platform: "web" });
  onMessage(messaging, (message) => {
    const note = message.notification;
    if (note) new Notification(note.title, { body: note.body });
  });
}
