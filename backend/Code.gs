// =====================================================================================
// RETIRED — kept only for reference. Not used by the app any more.
// The Google Sheet + Apps Script backend was replaced by Neon Postgres and the
// Neon Function in neon/functions/api.ts (same actions, same answers).
// Every line below is commented out on purpose.
// When the Neon backend is working, you can also archive the Apps Script deployment:
//   Apps Script → Deploy → Manage deployments → Archive.
// =====================================================================================
// /**
//  * Tour Guide — community places backend (free, runs on Google Apps Script)
//  * -----------------------------------------------------------------------
//  * Stores place suggestions and approved places in a Google Sheet, and the
//  * photos/videos in a Google Drive folder — all in YOUR (the admin's) Google account.
//  *
//  * SETUP (one time, ~10 minutes)
//  *  1. Create a new Google Sheet (sheets.new). Name it "Tour Guide DB".
//  *  2. In the Sheet: Extensions → Apps Script. Delete the sample code, paste this whole file, Save.
//  *  3. Create a Drive folder for uploads (e.g. "Tour Guide media"). Open it; copy the ID from the
//  *     URL (the part after /folders/).
//  *  4. In Apps Script: Project Settings (gear icon) → Script properties → Add:
//  *       CLIENT_ID     = your Google OAuth Client ID (same one the app uses)
//  *       ADMIN_EMAILS  = your Gmail address (comma-separate to add more admins)
//  *       FOLDER_ID     = the Drive folder ID from step 3
//  *  5. Select the function "setup" in the toolbar and click Run once. Approve the permissions
//  *     (it creates the "Requests" and "Places" tabs).
//  *  6. Deploy → New deployment → type "Web app":
//  *       Execute as: Me        Who has access: Anyone
//  *     Click Deploy and copy the Web app URL (ends with /exec).
//  *  7. Put that URL in tour-guide.html → BACKEND_URL (top of the account section).
//  *  After editing this code later: Deploy → Manage deployments → Edit → Version: New version → Deploy
//  *  (the /exec URL stays the same).
//  */
//
// var REQ = 'Requests', PL = 'Places', PC = 'PlaceCache';
// var PC_COLS = ['key','updated','json'];
// // Our own tourist-place database. Grows by itself from searches and from the admin's "Add an area".
// // Help & Support messages from the app
// var SUP = 'Support', SUP_COLS = ['id','created','email','name','type','message','device','page','media','status','reply','repliedBy','repliedAt'];
// var DB = 'PlaceDB', DB_COLS = ['id','name','region','state','category','lat','lng','source','addedBy','added','active'];
// var REQ_COLS = ['id','created','email','name','category','description','lat','lng','media','status','adminNote','reviewedBy','reviewedAt','placeId','kind','fee','ownership','season','tod','tip'];
// var PL_COLS  = ['id','name','category','description','lat','lng','media','addedBy','approvedBy','approvedAt','active','fee','ownership','season','tod','tip'];
// // entry fees reported by travellers and approved by an admin
// // entry fees and best time to visit (season / time of day), approved by an admin
// var FEE = 'Fees', FEE_COLS = ['key','name','lat','lng','fee','reportedBy','approvedBy','updated','season','tod','tip'];
// var SEASONS = ['summer','monsoon','autumn','winter'], TODS = ['morning','day','evening','night'];
// function pick(v, ok) { return String(v || '').toLowerCase().split(/[\s,;]+/).filter(function (x, i, a) { return ok.indexOf(x) > -1 && a.indexOf(x) === i; }).join(','); }
// var MAX_FILE_BYTES = 30 * 1024 * 1024, MAX_FILES = 10;
//
// function prop(k) { return PropertiesService.getScriptProperties().getProperty(k) || ''; }
// function admins() { return prop('ADMIN_EMAILS').toLowerCase().split(/[\s,;]+/).filter(String); }
// function book() { return SpreadsheetApp.getActiveSpreadsheet(); }
// function sheet(name, cols) {
//   var s = book().getSheetByName(name);
//   if (!s) { s = book().insertSheet(name); s.appendRow(cols); s.setFrozenRows(1); }
//   return s;
// }
// function addHeaders(name, cols) { var s = sheet(name, cols), h = s.getRange(1, 1, 1, cols.length).getValues()[0], ch = false;
//   cols.forEach(function (c, i) { if (!String(h[i] || '').trim()) { h[i] = c; ch = true; } }); if (ch) s.getRange(1, 1, 1, cols.length).setValues([h]); return s; }
// function setup() { sheet(SUP, SUP_COLS); addHeaders(SUP, SUP_COLS); addHeaders(REQ, REQ_COLS); addHeaders(PL, PL_COLS); addHeaders(FEE, FEE_COLS); sheet(REQ, REQ_COLS); sheet(PL, PL_COLS); sheet(FEE, FEE_COLS); sheet(PC, PC_COLS); sheet(DB, DB_COLS); fixDbHeader(); DriveApp.getFolderById(prop('FOLDER_ID')); return 'ok'; }
//
// function out(o) { return ContentService.createTextOutput(JSON.stringify(o)).setMimeType(ContentService.MimeType.JSON); }
// function rows(s, cols) {
//   var v = s.getDataRange().getValues(); v.shift();
//   return v.map(function (r, i) { var o = { _row: i + 2 }; cols.forEach(function (c, j) { o[c] = r[j]; }); return o; });
// }
// function clean(o) { var c = {}; for (var k in o) if (k !== '_row') c[k] = o[k]; try { c.media = JSON.parse(c.media || '[]'); } catch (e) { c.media = []; } return c; }
// function str(v, n) { return String(v == null ? '' : v).slice(0, n || 500); }
//
// // Verify the Google access token sent by the app and return the signed-in email.
// function who(token) {
//   if (!token) throw 'Please sign in with Google.';
//   var r = UrlFetchApp.fetch('https://oauth2.googleapis.com/tokeninfo?access_token=' + encodeURIComponent(token), { muteHttpExceptions: true });
//   if (r.getResponseCode() !== 200) throw 'Your sign-in has expired. Please try again.';
//   // CLIENT_ID may list several OAuth client IDs (web, Android, iOS), separated by commas
//   var t = JSON.parse(r.getContentText()), ids = prop('CLIENT_ID').split(/[\s,;]+/).filter(String);
//   if (ids.length && ids.indexOf(t.aud) < 0 && ids.indexOf(t.azp) < 0) throw 'This sign-in is not for the Tour Guide app.';
//   if (!t.email || String(t.email_verified) !== 'true') throw 'Your Google account email is not verified.';
//   var email = String(t.email).toLowerCase();
//   return { email: email, admin: admins().indexOf(email) > -1 };
// }
//
// // Public: list of approved places (cached for 5 minutes).
// function doGet(e) {
//   var a = (e && e.parameter && e.parameter.action) || 'places';
//   if (a === 'cache') return getCache(str(e.parameter.k, 80));
//   if (a === 'names') return out(dbNames());
//   if (a === 'seasonal') return out(seasonal());
//   if (a === 'fees') return out(feesNear(+e.parameter.lat, +e.parameter.lng, Math.min(100000, +e.parameter.r || 30000)));
//   if (a === 'near') return out(near(+e.parameter.lat, +e.parameter.lng, Math.min(50000, +e.parameter.r || 10000), str(e.parameter.q, 80)));
//   if (a !== 'places') return out({ ok: true });
//   var c = CacheService.getScriptCache(), hit = c.get('places');
//   if (hit) return ContentService.createTextOutput(hit).setMimeType(ContentService.MimeType.JSON);
//   var list = rows(sheet(PL, PL_COLS), PL_COLS).filter(function (p) { return p.active === true || p.active === 'TRUE'; })
//     .map(function (p) { p = clean(p); delete p.addedBy; delete p.approvedBy; delete p.active; return p; });
//   var body = JSON.stringify({ ok: true, places: list, t: Date.now() });
//   if (body.length < 90000) c.put('places', body, 300);
//   return ContentService.createTextOutput(body).setMimeType(ContentService.MimeType.JSON);
// }
//
// function doPost(e) {
//   try {
//     var b = JSON.parse(e.postData.contents || '{}'), u = who(b.token), lock;
//     switch (b.action) {
//       case 'whoami': return out({ ok: true, email: u.email, admin: u.admin });
//
//       case 'putCache': putCache(str(b.k, 80), b.list); return out({ ok: true });
//
//       case 'addPlaces': { var n = addPlaces(u, b.list); return out({ ok: true, added: n }); }
//
//       case 'dbList': { // admin: browse / search the place database
//         if (!u.admin) throw 'Admins only.';
//         fixDbHeader();
//         var dsh = sheet(DB, DB_COLS), H = hdr(dsh), q = str(b.q, 60).toLowerCase(), dv = dsh.getDataRange().getValues(); dv.shift();
//         var gv = function (r, k) { return H[k] == null ? '' : r[H[k]]; };
//         var hits = dv.filter(function (r) { return !q || (String(gv(r, 'name')) + ' ' + String(gv(r, 'region'))).toLowerCase().indexOf(q) > -1; });
//         return out({ ok: true, total: dv.length, matches: hits.length, places: hits.slice(-200).reverse().map(function (r) {
//           return { id: gv(r, 'id'), name: gv(r, 'name'), region: gv(r, 'region'), category: gv(r, 'category'), lat: num(gv(r, 'lat')), lng: num(gv(r, 'lng')), source: gv(r, 'source'),
//             addedBy: gv(r, 'addedby'), added: gv(r, 'added'), active: H.active == null || isOn(gv(r, 'active')), bad: !isFinite(num(gv(r, 'lat'))) || !isFinite(num(gv(r, 'lng'))) }; }) });
//       }
//
//       case 'dbSetActive': { // admin: hide / show one place
//         if (!u.admin) throw 'Admins only.';
//         var ds = sheet(DB, DB_COLS), f = findKey(ds, str(b.id, 40)); if (!f) throw 'Place not found.';
//         ds.getRange(f.getRow(), hdr(ds).active + 1).setValue(!!b.active);
//         dbChanged();
//         return out({ ok: true });
//       }
//
//       case 'submit': { // step 1: create the request
//         var q = b.req || {}, lat = +q.lat, lng = +q.lng;
//         if (!str(q.name, 120).trim()) throw 'Please give the place a name.';
//         if (!(Math.abs(lat) <= 90 && Math.abs(lng) <= 180)) throw 'The pin location is not valid.';
//         var id = 'R' + Date.now().toString(36) + Math.floor(Math.random() * 1e4);
//         lock = LockService.getScriptLock(); lock.waitLock(20000);
//         addHeaders(REQ, REQ_COLS).appendRow([id, new Date(), u.email, str(q.name, 120), str(q.category, 40), str(q.description, 2000), lat, lng, '[]', 'uploading', '', '', '', '', 'place', str(q.fee, 120), q.ownership === 'private' ? 'private' : 'public', pick(q.season, SEASONS), pick(q.tod, TODS), str(q.tip, 200)]);
//         lock.releaseLock();
//         return out({ ok: true, id: id });
//       }
//
//       case 'submitFee': { // a traveller reports the entry fee of an existing place
//         var fq = b.req || {}, flat = +fq.lat, flng = +fq.lng;
//         if (!str(fq.name, 120).trim() || !(Math.abs(flat) <= 90 && Math.abs(flng) <= 180)) throw 'Place details are missing.';
//         if (!str(fq.fee, 120).trim()) throw 'Please give the entry fee.';
//         var fid = 'F' + Date.now().toString(36) + Math.floor(Math.random() * 1e4);
//         lock = LockService.getScriptLock(); lock.waitLock(20000);
//         addHeaders(REQ, REQ_COLS).appendRow([fid, new Date(), u.email, str(fq.name, 120), str(fq.category, 40), str(fq.note, 500), flat, flng, '[]', 'pending', '', '', '', '', 'fee', str(fq.fee, 120), '', '', '', '']);
//         lock.releaseLock();
//         return out({ ok: true, id: fid });
//       }
//
//       case 'submitTime': { // a traveller suggests the best season / time of day for a place
//         var tq = b.req || {}, tlat = +tq.lat, tlng = +tq.lng, ts = pick(tq.season, SEASONS), tt = pick(tq.tod, TODS);
//         if (!str(tq.name, 120).trim() || !(Math.abs(tlat) <= 90 && Math.abs(tlng) <= 180)) throw 'Place details are missing.';
//         if (!ts && !tt) throw 'Please choose a season or a time of day.';
//         var tid = 'T' + Date.now().toString(36) + Math.floor(Math.random() * 1e4);
//         lock = LockService.getScriptLock(); lock.waitLock(20000);
//         addHeaders(REQ, REQ_COLS).appendRow([tid, new Date(), u.email, str(tq.name, 120), str(tq.category, 40), '', tlat, tlng, '[]', 'pending', '', '', '', '', 'time', '', '', ts, tt, str(tq.tip, 200)]);
//         lock.releaseLock();
//         return out({ ok: true, id: tid });
//       }
//
//       case 'upload': { // step 2: one photo/video at a time
//         var r = findReq(b.id); if (!r || r.email !== u.email || r.status !== 'uploading') throw 'Request not found.';
//         var media = JSON.parse(r.media || '[]'); if (media.length >= MAX_FILES) throw 'Too many files.';
//         var f = b.file || {}, type = str(f.type, 80);
//         if (!/^(image|video)\//.test(type)) throw 'Only photos and videos are allowed.';
//         var bytes = Utilities.base64Decode(f.data || ''); if (bytes.length > MAX_FILE_BYTES) throw 'File too large.';
//         var folder = DriveApp.getFolderById(prop('FOLDER_ID'));
//         var file = folder.createFile(Utilities.newBlob(bytes, type, r.id + '-' + (media.length + 1) + '-' + str(f.name, 60)));
//         file.setSharing(DriveApp.Access.ANYONE_WITH_LINK, DriveApp.Permission.VIEW);
//         media.push({ id: file.getId(), type: type.indexOf('video') === 0 ? 'video' : 'image' });
//         lock = LockService.getScriptLock(); lock.waitLock(20000);
//         sheet(REQ, REQ_COLS).getRange(r._row, REQ_COLS.indexOf('media') + 1).setValue(JSON.stringify(media));
//         lock.releaseLock();
//         return out({ ok: true, media: media });
//       }
//
//       case 'finish': { // step 3: send for review
//         var r2 = findReq(b.id); if (!r2 || r2.email !== u.email) throw 'Request not found.';
//         sheet(REQ, REQ_COLS).getRange(r2._row, REQ_COLS.indexOf('status') + 1).setValue('pending');
//         return out({ ok: true });
//       }
//
//       case 'support': { // a signed-in user sends feedback / a problem report (optional screenshot)
//         var it = b.item || {}, ty = ['problem','question','idea','feedback'].indexOf(it.type) > -1 ? it.type : 'feedback', msg = str(it.message, 3000).trim();
//         if (msg.length < 5) throw 'Please write a few words.';
//         var recent = rows(sheet(SUP, SUP_COLS), SUP_COLS).filter(function (x) { return x.email === u.email && new Date() - new Date(x.created) < 3600000; }).length;
//         if (recent >= 10) throw 'Too many messages in the last hour. Please try again later.';
//         var sid = 'S' + Date.now().toString(36) + Math.floor(Math.random() * 1e4), smedia = [];
//         if (it.file && it.file.data) {
//           var sty = str(it.file.type, 80); if (!/^image\//.test(sty)) throw 'Screenshots must be pictures.';
//           var sb = Utilities.base64Decode(it.file.data); if (sb.length > 8 * 1024 * 1024) throw 'Screenshot too large.';
//           var sf = DriveApp.getFolderById(prop('FOLDER_ID')).createFile(Utilities.newBlob(sb, sty, sid + '-' + str(it.file.name, 60)));
//           sf.setSharing(DriveApp.Access.ANYONE_WITH_LINK, DriveApp.Permission.VIEW); smedia.push({ id: sf.getId(), type: 'image' });
//         }
//         lock = LockService.getScriptLock(); lock.waitLock(20000);
//         addHeaders(SUP, SUP_COLS).appendRow([sid, new Date(), u.email, str(it.name, 80), ty, msg, str(it.device, 2000), str(it.page, 200), JSON.stringify(smedia), 'open', '', '', '']);
//         lock.releaseLock();
//         return out({ ok: true, id: sid });
//       }
//
//       case 'mySupport':
//         return out({ ok: true, items: rows(sheet(SUP, SUP_COLS), SUP_COLS).filter(function (x) { return x.email === u.email; }).map(clean).map(function (x) { delete x.device; delete x.repliedBy; return x; }).reverse() });
//
//       case 'supportList': { // admin inbox
//         if (!u.admin) throw 'Admins only.';
//         var sall = rows(sheet(SUP, SUP_COLS), SUP_COLS), sf2 = str(b.status, 20) || 'open';
//         return out({ ok: true, open: sall.filter(function (x) { return x.status !== 'resolved'; }).length, items: sall.filter(function (x) { return sf2 === 'all' || (sf2 === 'resolved' ? x.status === 'resolved' : x.status !== 'resolved'); }).map(clean).reverse() });
//       }
//
//       case 'supportUpdate': { // admin: reply and/or change status
//         if (!u.admin) throw 'Admins only.';
//         var ss = sheet(SUP, SUP_COLS), sr = rows(ss, SUP_COLS).filter(function (x) { return x.id === str(b.id, 40); })[0]; if (!sr) throw 'Message not found.';
//         lock = LockService.getScriptLock(); lock.waitLock(20000);
//         if (b.status === 'open' || b.status === 'resolved') ss.getRange(sr._row, SUP_COLS.indexOf('status') + 1).setValue(b.status);
//         if (b.reply != null) { ss.getRange(sr._row, SUP_COLS.indexOf('reply') + 1, 1, 3).setValues([[str(b.reply, 1500), u.email, new Date()]]); }
//         lock.releaseLock();
//         return out({ ok: true });
//       }
//
//       case 'mine':
//         return out({ ok: true, requests: rows(sheet(REQ, REQ_COLS), REQ_COLS).filter(function (r) { return r.email === u.email; }).map(clean).reverse() });
//
//       case 'list': { // admin
//         if (!u.admin) throw 'Admins only.';
//         var st = str(b.status, 20) || 'pending';
//         if (st === 'places') return out({ ok: true, places: rows(sheet(PL, PL_COLS), PL_COLS).map(clean).reverse() });
//         return out({ ok: true, requests: rows(sheet(REQ, REQ_COLS), REQ_COLS).filter(function (r) { return r.status === st; }).map(clean).reverse() });
//       }
//
//       case 'review': { // admin: approve / reject
//         if (!u.admin) throw 'Admins only.';
//         var rr = findReq(b.id); if (!rr) throw 'Request not found.';
//         if (rr.status !== 'pending') throw 'This request was already reviewed.';
//         var s = sheet(REQ, REQ_COLS), now = new Date(), pid = '';
//         lock = LockService.getScriptLock(); lock.waitLock(20000);
//         if (b.decision === 'approve' && rr.kind === 'fee') {
//           upsertFee(rr.name, +rr.lat, +rr.lng, str(b.fee != null ? b.fee : rr.fee, 120), rr.email, u.email);
//         } else if (b.decision === 'approve' && rr.kind === 'time') {
//           upsertTime(rr.name, +rr.lat, +rr.lng, pick(b.season != null ? b.season : rr.season, SEASONS), pick(b.tod != null ? b.tod : rr.tod, TODS), str(b.tip != null ? b.tip : rr.tip, 200), rr.email, u.email);
//         } else if (b.decision === 'approve') {
//           pid = 'P' + Date.now().toString(36);
//           var lat2 = isFinite(+b.lat) ? +b.lat : rr.lat, lng2 = isFinite(+b.lng) ? +b.lng : rr.lng;
//           sheet(PL, PL_COLS).appendRow([pid, str(b.name || rr.name, 120), str(b.category || rr.category, 40), str(b.description != null ? b.description : rr.description, 2000),
//             lat2, lng2, JSON.stringify((JSON.parse(rr.media || '[]')).filter(function (m) { return !b.drop || b.drop.indexOf(m.id) < 0; })), rr.email, u.email, now, true, str(b.fee != null ? b.fee : rr.fee, 120), ((b.ownership || rr.ownership) === 'private') ? 'private' : 'public',
//             pick(b.season != null ? b.season : rr.season, SEASONS), pick(b.tod != null ? b.tod : rr.tod, TODS), str(b.tip != null ? b.tip : rr.tip, 200)]);
//         }
//         var row = s.getRange(rr._row, 1, 1, REQ_COLS.length).getValues()[0];
//         row[REQ_COLS.indexOf('status')] = b.decision === 'approve' ? 'approved' : 'rejected';
//         row[REQ_COLS.indexOf('adminNote')] = str(b.note, 500);
//         row[REQ_COLS.indexOf('reviewedBy')] = u.email; row[REQ_COLS.indexOf('reviewedAt')] = now; row[REQ_COLS.indexOf('placeId')] = pid;
//         s.getRange(rr._row, 1, 1, REQ_COLS.length).setValues([row]);
//         lock.releaseLock(); CacheService.getScriptCache().removeAll(['places', 'names1']); CacheService.getScriptCache().remove('fees2');
//         return out({ ok: true, placeId: pid });
//       }
//
//       case 'deleteReq': { // admin: remove a request (e.g. a test) and its uploaded files
//         if (!u.admin) throw 'Admins only.';
//         var dr = findReq(str(b.id, 40)); if (!dr) throw 'Request not found.';
//         JSON.parse(dr.media || '[]').forEach(function (m) { try { DriveApp.getFileById(m.id).setTrashed(true); } catch (x) {} });
//         lock = LockService.getScriptLock(); lock.waitLock(20000);
//         var rq = findReq(dr.id); if (rq) sheet(REQ, REQ_COLS).deleteRow(rq._row);
//         lock.releaseLock();
//         return out({ ok: true });
//       }
//
//       case 'setActive': { // admin: hide / show an approved place
//         if (!u.admin) throw 'Admins only.';
//         var ps = sheet(PL, PL_COLS), p = rows(ps, PL_COLS).filter(function (x) { return x.id === b.id; })[0]; if (!p) throw 'Place not found.';
//         ps.getRange(p._row, PL_COLS.indexOf('active') + 1).setValue(!!b.active);
//         CacheService.getScriptCache().removeAll(['places', 'names1']);
//         return out({ ok: true });
//       }
//     }
//     throw 'Unknown action.';
//   } catch (err) {
//     try { if (lock) lock.releaseLock(); } catch (x) {}
//     return out({ ok: false, error: String(err && err.message || err) });
//   }
// }
// // Shared search cache: the first person to search a destination saves the result here,
// // so everyone after gets the tourist-place list in about a second.
// function text(body) { return ContentService.createTextOutput(body).setMimeType(ContentService.MimeType.JSON); }
// function findKey(s, k) { return s.getRange('A:A').createTextFinder(k).matchEntireCell(true).findNext(); }
// function getCache(k) {
//   var c = CacheService.getScriptCache(), hit = c.get('pc:' + k);
//   if (hit) return text(hit);
//   var s = sheet(PC, PC_COLS), f = findKey(s, k);
//   if (!f) return out({ ok: true, miss: true });
//   var row = s.getRange(f.getRow(), 1, 1, 3).getValues()[0];
//   var body = JSON.stringify({ ok: true, t: new Date(row[1]).getTime(), list: JSON.parse(row[2]) });
//   if (body.length < 90000) c.put('pc:' + k, body, 21600);
//   return text(body);
// }
// function putCache(k, list) {
//   if (!/^pl2:-?\d{1,2}\.\d{2},-?\d{1,3}\.\d{2}:\d{3,6}$/.test(k)) throw 'Bad cache key.';
//   if (!Array.isArray(list) || !list.length || list.length > 60) throw 'Bad list.';
//   var clean = list.map(function (p) { return { n: str(p.n, 120), a: +p.a, o: +p.o, t: str(p.t, 40), d: Math.round((+p.d || 0) * 100) / 100 }; })
//     .filter(function (p) { return p.n && isFinite(p.a) && isFinite(p.o); });
//   var json = JSON.stringify(clean); if (json.length > 45000) throw 'List too large.';
//   var lock = LockService.getScriptLock(); lock.waitLock(20000);
//   try {
//     var s = sheet(PC, PC_COLS), f = findKey(s, k), now = new Date();
//     if (f) s.getRange(f.getRow(), 1, 1, 3).setValues([[k, now, json]]); else s.appendRow([k, now, json]);
//   } finally { lock.releaseLock(); }
//   CacheService.getScriptCache().remove('pc:' + k);
// }
// // ---------- PlaceDB ----------
// function hav(a, b, c, d) { var p = Math.PI / 180, x = Math.sin((c - a) * p / 2), y = Math.sin((d - b) * p / 2); return 12742 * Math.asin(Math.sqrt(x * x + Math.cos(a * p) * Math.cos(c * p) * y * y)); }
// function isOn(v) { return v === true || v === 'TRUE'; }
// // Columns are found by their header names, so extra columns (region, state, notes...) are fine in any order.
// function hdr(s) { var m = {}; s.getRange(1, 1, 1, Math.max(1, s.getLastColumn())).getValues()[0].forEach(function (x, i) { x = String(x).trim().toLowerCase(); if (x && m[x] == null) m[x] = i; }); return m; }
// function num(v) { var n = parseFloat(String(v).replace(',', '.')); return isFinite(n) ? n : NaN; }
// // Repairs the header when rows were pasted with region/state columns but the header still has the old layout.
// function fixDbHeader() {
//   var s = sheet(DB, DB_COLS), lc = s.getLastColumn(), h = s.getRange(1, 1, 1, lc).getValues()[0].map(function (x) { return String(x).trim().toLowerCase(); });
//   if (h.indexOf('region') > -1) return false;
//   if (s.getLastRow() > 1 && lc >= 11) {
//     var r = s.getRange(2, 1, 1, 11).getValues()[0];
//     if (isFinite(num(r[5])) && isFinite(num(r[6])) && !isFinite(num(r[3]))) { s.getRange(1, 1, 1, 11).setValues([DB_COLS]); dbChanged(); return true; }
//   }
//   if (h[2] === 'category' && h[3] === 'lat') { s.insertColumnsAfter(2, 2); s.getRange(1, 3, 1, 2).setValues([['region', 'state']]); dbChanged(); return true; }
//   return false;
// }
// // ---------- fast lookups: grid index ----------
// // Places are grouped into cells of 0.5 deg (about 55 km). A search reads only the few cells around the destination
// // from the cache (milliseconds), instead of loading the whole sheet. The sheet is read in full only when the cache is rebuilt.
// var CELL = 0.5, CTTL = 21600;
// function cellOf(lat, lng) { return 'c:' + Math.floor(lat / CELL) + '_' + Math.floor(lng / CELL); }
// function dbRows() {
//   fixDbHeader();
//   var s = sheet(DB, DB_COLS), H = hdr(s), v = s.getDataRange().getValues(); v.shift();
//   var g = function (r, k) { return H[k] == null ? '' : r[H[k]]; };
//   return v.filter(function (r) { return (H.active == null || isOn(g(r, 'active'))) && String(g(r, 'name')).trim() && isFinite(num(g(r, 'lat'))) && isFinite(num(g(r, 'lng'))); })
//     .map(function (r) { return [String(g(r, 'name')).trim(), String(g(r, 'category')), num(g(r, 'lat')), num(g(r, 'lng')), String(g(r, 'source')), String(g(r, 'region'))]; });
// }
// function putCells(groups, keys) {
//   var c = CacheService.getScriptCache(), o = {}, n = 0;
//   keys.forEach(function (k) { var j = JSON.stringify(groups[k] || []); if (j.length < 95000) { o[k] = j; n++; } });
//   var ks = Object.keys(o); for (var i = 0; i < ks.length; i += 200) { var part = {}; ks.slice(i, i + 200).forEach(function (k) { part[k] = o[k]; }); try { c.putAll(part, CTTL); } catch (x) {} }
// }
// function buildCells() {
//   var groups = {}; dbRows().forEach(function (p) { var k = cellOf(p[2], p[3]); (groups[k] = groups[k] || []).push(p); });
//   var keys = Object.keys(groups); putCells(groups, keys);
//   try { CacheService.getScriptCache().put('c:index', JSON.stringify(keys), CTTL); } catch (x) {}
//   return groups;
// }
// function cellsAround(lat, lng, km) {
//   var dLat = km / 111, dLng = km / (111 * Math.max(0.2, Math.cos(lat * Math.PI / 180))), want = [];
//   for (var a = Math.floor((lat - dLat) / CELL); a <= Math.floor((lat + dLat) / CELL); a++)
//     for (var b = Math.floor((lng - dLng) / CELL); b <= Math.floor((lng + dLng) / CELL); b++) want.push('c:' + a + '_' + b);
//   var c = CacheService.getScriptCache(), idx = c.get('c:index'), out = [];
//   if (idx) {
//     var have = {}; JSON.parse(idx).forEach(function (k) { have[k] = 1; });
//     var need = want.filter(function (k) { return have[k]; }), got = need.length ? c.getAll(need) : {};
//     if (need.every(function (k) { return got[k] != null; })) { need.forEach(function (k) { out = out.concat(JSON.parse(got[k])); }); return out; }
//   }
//   var groups = buildCells(); want.forEach(function (k) { if (groups[k]) out = out.concat(groups[k]); }); return out;
// }
// function cellsAdd(rows) { // keep the index fresh after new places are saved, without a rebuild
//   var c = CacheService.getScriptCache(), idx = c.get('c:index'); if (!idx) return;
//   var keys = JSON.parse(idx), add = {};
//   rows.forEach(function (p) { var k = cellOf(p[2], p[3]); (add[k] = add[k] || []).push(p); });
//   var ks = Object.keys(add), got = c.getAll(ks), groups = {};
//   for (var i = 0; i < ks.length; i++) { var k = ks[i]; if (keys.indexOf(k) > -1 && got[k] == null) { c.remove('c:index'); return; } groups[k] = (got[k] ? JSON.parse(got[k]) : []).concat(add[k]); if (keys.indexOf(k) < 0) keys.push(k); }
//   putCells(groups, ks); c.put('c:index', JSON.stringify(keys), CTTL);
// }
// function dbChanged() { CacheService.getScriptCache().removeAll(['c:index', 'names1']); }
// // compact list of place names for instant search-as-you-type in the app: [name, lat, lng, region, state, kind] (kind 1 = district/region, 2 = community place)
// function dbNames() {
//   var c = CacheService.getScriptCache(), hit = c.get('names1'); if (hit) return { ok: true, names: JSON.parse(hit) };
//   fixDbHeader();
//   var s = sheet(DB, DB_COLS), H = hdr(s), v = s.getDataRange().getValues(); v.shift();
//   var gv = function (r, k) { return H[k] == null ? '' : r[H[k]]; }, seen = {}, outp = [], reg = {};
//   v.forEach(function (r) {
//     if (H.active != null && !isOn(gv(r, 'active'))) return;
//     var n = String(gv(r, 'name')).trim(), la = num(gv(r, 'lat')), lo = num(gv(r, 'lng')); if (!n || !isFinite(la) || !isFinite(lo)) return;
//     var k = la.toFixed(4) + ',' + lo.toFixed(4); if (seen[k]) return; seen[k] = 1;     // one name per spot
//     var rg = String(gv(r, 'region')).trim(), st = String(gv(r, 'state')).trim();
//     outp.push([n, Math.round(la * 1e4) / 1e4, Math.round(lo * 1e4) / 1e4, rg, st]);
//     if (rg) { var q = reg[rg + '|' + st] || (reg[rg + '|' + st] = [0, 0, 0]); q[0] += la; q[1] += lo; q[2]++; }
//   });
//   Object.keys(reg).forEach(function (k) { var q = reg[k], p = k.split('|'); outp.push([p[0], Math.round(q[0] / q[2] * 1e4) / 1e4, Math.round(q[1] / q[2] * 1e4) / 1e4, '', p[1], 1]); });
//   rows(sheet(PL, PL_COLS), PL_COLS).forEach(function (p) { if (isOn(p.active) && isFinite(+p.lat) && isFinite(+p.lng)) outp.push([String(p.name), +p.lat, +p.lng, '', '', 2]); });
//   outp = outp.slice(0, 8000);
//   var j = JSON.stringify(outp); if (j.length < 95000) c.put('names1', j, 21600);
//   return { ok: true, names: outp };
// }
// // places within r metres, plus any whose name or region matches what was searched (within 100 km), e.g. every "Valparai" place
// function near(lat, lng, r, q) {
//   if (!isFinite(lat) || !isFinite(lng)) return { ok: false, error: 'Bad location.' };
//   var km = r / 1000, out1 = [];
//   q = String(q || '').trim().toLowerCase();
//   var qs = q.length >= 3 ? q.split(/[\s,]+/).filter(function (w) { return w.length >= 3; }) : [];
//   cellsAround(lat, lng, Math.max(km, qs.length ? 100 : 0)).forEach(function (p) {
//     var d = hav(lat, lng, p[2], p[3]), txt = (p[0] + ' ' + p[5]).toLowerCase();
//     if (d <= km || (d <= 100 && qs.length && qs.some(function (w) { return txt.indexOf(w) > -1; })))
//       out1.push({ n: p[0], t: p[1], a: p[2], o: p[3], s: p[4], d: Math.round(d * 100) / 100 });
//   });
//   out1.sort(function (x, y) { return x.d - y.d; });
//   return { ok: true, places: out1.slice(0, 80), total: out1.length };
// }
// function addPlaces(u, list) {
//   if (!Array.isArray(list) || !list.length) return 0;
//   var src = { osm: 1, tt: 1, wiki: 1, admin: 1, search: 1 };
//   var clean = list.slice(0, 100).map(function (p) { return { n: str(p.n, 120).trim(), t: str(p.t, 40), a: +p.a, o: +p.o, s: src[p.s] ? p.s : 'search' }; })
//     .filter(function (p) { return p.n && Math.abs(p.a) <= 90 && Math.abs(p.o) <= 180; });
//   var lock = LockService.getScriptLock(), add = []; lock.waitLock(25000);
//   try {
//     fixDbHeader();
//     var s = sheet(DB, DB_COLS), H = hdr(s), W = s.getLastColumn(), v = s.getDataRange().getValues(); v.shift();
//     var have = v.map(function (r) { return [String(r[H.name]).toLowerCase(), num(r[H.lat]), num(r[H.lng])]; }), now = new Date();
//     clean.forEach(function (p) {
//       var ln = p.n.toLowerCase();
//       var dup = have.some(function (h) { var d = hav(p.a, p.o, h[1], h[2]); return d < 0.04 || (h[0] === ln && d < 1); });
//       if (dup) return; have.push([ln, p.a, p.o]);
//       var row = []; for (var i = 0; i < W; i++) row.push('');
//       var put = function (k, val) { if (H[k] != null) row[H[k]] = val; };
//       put('id', 'D' + now.getTime().toString(36) + add.length); put('name', p.n); put('category', p.t); put('lat', p.a); put('lng', p.o);
//       put('source', p.s); put('addedby', u.email); put('added', now); put('active', true);
//       add.push(row);
//     });
//     if (add.length) s.getRange(s.getLastRow() + 1, 1, add.length, W).setValues(add);
//   } finally { lock.releaseLock(); }
//   if (add.length) cellsAdd(add.map(function (r) { return [r[H.name], r[H.category] || '', r[H.lat], r[H.lng], r[H.source] || '', H.region != null ? r[H.region] : '']; }));
//   return add.length;
// }
// // ---------- entry fees ----------
// function feeKey(n, lat, lng) { return String(n).toLowerCase().trim() + '@' + (+lat).toFixed(3) + ',' + (+lng).toFixed(3); }
// function upsertInfo(n, lat, lng, set, by, admin) { // merge into the place's row, keeping the other fields
//   var s = addHeaders(FEE, FEE_COLS), k = feeKey(n, lat, lng), f = findKey(s, k), W = FEE_COLS.length;
//   var row = f ? s.getRange(f.getRow(), 1, 1, W).getValues()[0] : FEE_COLS.map(function () { return ''; });
//   row[0] = k; row[1] = n; row[2] = lat; row[3] = lng; row[5] = by; row[6] = admin; row[7] = new Date();
//   Object.keys(set).forEach(function (c) { row[FEE_COLS.indexOf(c)] = set[c]; });
//   if (f) s.getRange(f.getRow(), 1, 1, W).setValues([row]); else s.getRange(s.getLastRow() + 1, 1, 1, W).setValues([row]);
//   CacheService.getScriptCache().remove('fees2');
// }
// function upsertFee(n, lat, lng, fee, by, admin) { upsertInfo(n, lat, lng, { fee: fee }, by, admin); }
// function upsertTime(n, lat, lng, season, tod, tip, by, admin) { upsertInfo(n, lat, lng, { season: season, tod: tod, tip: tip }, by, admin); }
// function infoAll() { // [name, lat, lng, fee, season, tod, tip, category]
//   var c = CacheService.getScriptCache(), hit = c.get('fees2'), all;
//   if (hit) all = JSON.parse(hit); else {
//     var s = sheet(FEE, FEE_COLS), W = Math.max(FEE_COLS.length, s.getLastColumn()), v = s.getRange(1, 1, Math.max(1, s.getLastRow()), W).getValues(); v.shift();
//     all = v.filter(function (x) { return x[1] && isFinite(+x[2]) && isFinite(+x[3]) && (String(x[4]).trim() || String(x[8] || '').trim() || String(x[9] || '').trim()); })
//       .map(function (x) { return [String(x[1]), +x[2], +x[3], String(x[4] || ''), String(x[8] || ''), String(x[9] || ''), String(x[10] || '')]; });
//     var j = JSON.stringify(all); if (j.length < 95000) c.put('fees2', j, 600);
//   }
//   // approved community places count too
//   rows(sheet(PL, PL_COLS), PL_COLS).forEach(function (p) {
//     if (isOn(p.active) && (String(p.fee || '').trim() || p.season || p.tod)) all.push([String(p.name), +p.lat, +p.lng, String(p.fee || ''), String(p.season || ''), String(p.tod || ''), String(p.tip || ''), String(p.category || '')]);
//   });
//   return all;
// }
// function infoObj(x) { return { n: x[0], a: x[1], o: x[2], f: x[3], s: x[4], t: x[5], p: x[6], c: x[7] || '' }; }
// function feesNear(lat, lng, r) {
//   if (!isFinite(lat) || !isFinite(lng)) return { ok: false, error: 'Bad location.' };
//   var km = r / 1000;
//   return { ok: true, fees: infoAll().filter(function (x) { return hav(lat, lng, x[1], x[2]) <= km; }).map(infoObj) };
// }
// function seasonal() { return { ok: true, places: infoAll().filter(function (x) { return x[4]; }).slice(0, 500).map(infoObj) }; }
// function findReq(id) { return rows(sheet(REQ, REQ_COLS), REQ_COLS).filter(function (r) { return r.id === id; })[0]; }
//