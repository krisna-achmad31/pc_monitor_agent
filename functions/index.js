///**
// * Import function triggers from their respective submodules:
// *
// * const {onCall} = require("firebase-functions/v2/https");
// * const {onDocumentWritten} = require("firebase-functions/v2/firestore");
// *
// * See a full list of supported triggers at https://firebase.google.com/docs/functions
// */
//
//const {setGlobalOptions} = require("firebase-functions");
//const {onRequest} = require("firebase-functions/https");
//const logger = require("firebase-functions/logger");
//
//// For cost control, you can set the maximum number of containers that can be
//// running at the same time. This helps mitigate the impact of unexpected
//// traffic spikes by instead downgrading performance. This limit is a
//// per-function limit. You can override the limit for each function using the
//// `maxInstances` option in the function's options, e.g.
//// `onRequest({ maxInstances: 5 }, (req, res) => { ... })`.
//// NOTE: setGlobalOptions does not apply to functions using the v1 API. V1
//// functions should each use functions.runWith({ maxInstances: 10 }) instead.
//// In the v1 API, each function can only serve one request per container, so
//// this will be the maximum concurrent request count.
//setGlobalOptions({ maxInstances: 10 });
//
//// Create and deploy your first functions
//// https://firebase.google.com/docs/functions/get-started
//
//// exports.helloWorld = onRequest((request, response) => {
////   logger.info("Hello logs!", {structuredData: true});
////   response.send("Hello from Firebase!");
//// });
const functions = require('firebase-functions');
const admin = require('firebase-admin');
admin.initializeApp();

exports.pcAutomationMonitor = functions.database.ref('/pc_metrics/{deviceId}')
    .onUpdate(async (change, context) => {
        const data = change.after.val();
        const previousData = change.before.val();
        const deviceId = context.params.deviceId;

        // Ambil token dan setting automation dari node yang sama
        // Pastikan di Mobile App Mas simpan token ke: pc_metrics/{deviceId}/fcm_token
        const fcmToken = data.fcm_token;
        const cpuThreshold = data.alert_cpu_threshold || 90; // Default 90%
        const isAlertEnabled = data.alert_enabled === true;

        if (!fcmToken) return null;

        // 1. Logika Notifikasi CPU Tinggi
        if (isAlertEnabled && data.cpu_usage > cpuThreshold && previousData.cpu_usage <= cpuThreshold) {
            const message = {
                notification: {
                    title: '🚨 High CPU Alert: ' + deviceId,
                    body: `Usage reached ${data.cpu_usage}%. Top Process: ${data.top_processes[0].Name}`,
                },
                token: fcmToken
            };
            return admin.messaging().send(message);
        }

        // 2. Logika Notifikasi PC Offline (Wasiat Terakhir)
        if (data.status === 'OFFLINE' && previousData.status === 'ONLINE') {
            const message = {
                notification: {
                    title: '💀 PC Disconnected!',
                    body: `${deviceId} is now offline. Check your connection.`,
                },
                token: fcmToken
            };
            return admin.messaging().send(message);
        }

        return null;
    });