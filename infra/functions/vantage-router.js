// Viewer-request function for vantage.desiramirez.com (infra/vantage.tf).
// Files pass through. /feed/<name>/... is the read-only relay to public data:
// only the exact requests the app makes get through, so it can't be used as an
// open proxy. scripts/serve-vantage.mjs runs this same file locally.
var EXACT = {
  '/feed/adsblol/v2/point/33.83/-118/250': true,
  '/feed/swpc/json/rtsw/rtsw_wind_1m.json': true,
  '/feed/swpc/products/summary/solar-wind-mag-field.json': true,
  '/feed/swpc/json/solar-cycle/observed-solar-cycle-indices.json': true,
  '/feed/spdf/pub/data/voyager/voyager1/particle/lecp/v1_ion_1day/v1_2012_ion_flux_1d.txt': true,
  '/feed/spdf/pub/data/voyager/voyager2/particle/lecp/v2_ion_flux_1day/v2_2018_ion_flux_1d.txt': true
};
var DAY = 86400000;

function only(query, wanted) {
  var keys = Object.keys(query);
  if (keys.length !== Object.keys(wanted).length) return false;
  for (var i = 0; i < keys.length; i++) {
    var param = query[keys[i]];
    var pattern = wanted[keys[i]];
    if (!pattern || param.multiValue || !pattern.test(decodeURIComponent(param.value))) return false;
  }
  return true;
}

function allowed(uri, query) {
  if (EXACT[uri]) return true;
  if (uri === '/feed/celestrak/NORAD/elements/gp.php') {
    return only(query, { GROUP: /^(stations|gps-ops|visual)$/, FORMAT: /^csv$/ });
  }
  if (uri === '/feed/celestrak/SOCRATES/table-socrates.php') {
    return only(query, { NAME: /^,$/, ORDER: /^MINRANGE$/, MAX: /^50$/ });
  }
  if (uri === '/feed/donki/DONKI/WS/get/WSAEnlilSimulations') {
    var date = /^\d{4}-\d{2}-\d{2}$/;
    if (!only(query, { startDate: date, endDate: date })) return false;
    var start = Date.parse(query.startDate.value);
    var end = Date.parse(query.endDate.value);
    return start <= end && end - start <= 60 * DAY && Math.abs(Date.now() - end) <= 2 * DAY;
  }
  return false;
}

function handler(event) {
  var request = event.request;
  var uri = request.uri;
  if (uri.indexOf('/feed/') === 0) {
    if (!allowed(uri, request.querystring)) {
      return { statusCode: 404, statusDescription: 'Not Found' };
    }
    if (EXACT[uri]) request.querystring = {};
    request.uri = uri.substring(uri.indexOf('/', 6));
    return request;
  }
  // The app reads ?view= in the browser; it never changes the file served.
  request.querystring = {};
  if (uri === '/') request.uri = '/index.html';
  return request;
}
