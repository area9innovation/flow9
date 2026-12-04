/**
 * IndexedDB Helper for Badge Count
 * Used by: firebase-messaging-sw.js and NotificationsSupport.hx
 * Shared badge database between Service Worker and Client
 */

var BADGE_DB_NAME = "FlowBadgeDB";
var BADGE_DB_VERSION = 1;

var badgeDb = null;
var badgeDbStatus = 'none'; // 'none', 'starting', 'ready', 'error'

function openBadgeDB() {
	if (badgeDbStatus === 'ready' && badgeDb) {
		return Promise.resolve(badgeDb);
	}

	if (badgeDbStatus === 'starting') {
		return new Promise(function(resolve, reject) {
			var checkInterval = setInterval(function() {
				if (badgeDbStatus === 'ready') {
					clearInterval(checkInterval);
					resolve(badgeDb);
				} else if (badgeDbStatus === 'error') {
					clearInterval(checkInterval);
					reject(new Error('Failed to open badge database'));
				}
			}, 100);
		});
	}

	badgeDbStatus = 'starting';

	return new Promise(function(resolve, reject) {
		var request = indexedDB.open(BADGE_DB_NAME, BADGE_DB_VERSION);

		request.onerror = function() {
			badgeDbStatus = 'error';
			reject(request.error);
		};

		request.onsuccess = function() {
			badgeDb = request.result;
			badgeDbStatus = 'ready';
			resolve(badgeDb);
		};

		request.onupgradeneeded = function(e) {
			var db = e.target.result;
			if (!db.objectStoreNames.contains('badge')) {
				db.createObjectStore('badge');
			}
		};
	});
}

function normalizeBadgeCount(value) {
	return Number.isFinite(value) ? Math.max(0, Math.min(0x7fffffff, Math.floor(value))) : 0;
}

function getBadgeCount() {
	return openBadgeDB().then(function(db) {
		return new Promise(function(resolve, reject) {
			var tx = db.transaction('badge', 'readonly');
			var store = tx.objectStore('badge');
			var request = store.get('count');

			request.onsuccess = function() {
				resolve(normalizeBadgeCount(request.result));
			};

			request.onerror = function() {
				resolve(0);
			};
		});
	}).catch(function() {
		return 0;
	});
}

function writeBadgeCount(count, increment) {
	return openBadgeDB().then(function(db) {
		return new Promise(function(resolve, reject) {
			var tx = db.transaction('badge', 'readwrite');
			var store = tx.objectStore('badge');
			var badgeCount = normalizeBadgeCount(count);
			tx.onabort = function() { reject(tx.error); };
			tx.oncomplete = function() { resolve(badgeCount); };
			if (increment) {
				var read = store.get('count');
				read.onsuccess = function() {
					badgeCount = normalizeBadgeCount(normalizeBadgeCount(read.result) + 1);
					store.put(badgeCount, 'count');
				};
			} else {
				store.put(badgeCount, 'count');
			}
		});
	}).then(function(badgeCount) {
		if (navigator.setAppBadge) return navigator.setAppBadge(badgeCount).catch(function() {});
	});
}

function setBadgeCount(count) {
	return writeBadgeCount(count, false);
}

function clearBadgeCount() {
	return setBadgeCount(0).then(function() {
		if (navigator.clearAppBadge) {
			return navigator.clearAppBadge().catch(function() {});
		}
	});
}

function incrementBadgeCount() {
	return writeBadgeCount(0, true);
}

function applyNotificationBadge(value) {
	if (value === 'inc') return incrementBadgeCount();
	if (typeof value === 'string') {
		value = value.trim();
		if (!/^[+-]?\d+$/.test(value)) return Promise.resolve();
		value = Number(value);
	}
	// Flow exposes the count as a signed 32-bit integer.
	if (!Number.isInteger(value) || value < -0x80000000 || value > 0x7fffffff) return Promise.resolve();
	return setBadgeCount(value);
}

if (typeof self !== 'undefined') {
	self.getBadgeCount = getBadgeCount;
	self.setBadgeCount = setBadgeCount;
	self.clearBadgeCount = clearBadgeCount;
	self.incrementBadgeCount = incrementBadgeCount;
	self.applyNotificationBadge = applyNotificationBadge;
}
