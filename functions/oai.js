// OAI-PMH endpoint for Cloudflare Pages (served at /oai).
//
// Copy this file to functions/oai.js in the site repository. It needs no
// editing: the base URL, identifier prefix, formats and datestamp come from
// /oai-static/endpoint.json, which the static_oai_pmh gem writes at build time.
//
// Every response is a file made at build time. This function only checks the
// arguments and returns the matching file, so it does no XML work and stays
// within the CPU limit of the free plan.
//
// from / until: when every record has the same datestamp (the default,
// "datestamp: uniform"), they are applied exactly: either the whole list
// matches or nothing does. With "datestamp: column" they are checked for
// syntax and the whole list is returned.
//
// Not supported, by design: resumptionToken (a whole list is one response).

const DIR = '/oai-static';
const DATE = /^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}:\d{2}Z)?$/;
const SAFE = /^[A-Za-z0-9._-]+$/;
const ARGS = {
  Identify: { required: [], optional: [] },
  ListMetadataFormats: { required: [], optional: ['identifier'] },
  ListSets: { required: [], optional: ['resumptionToken'] },
  ListIdentifiers: { required: ['metadataPrefix'], optional: ['from', 'until', 'set', 'resumptionToken'] },
  ListRecords: { required: ['metadataPrefix'], optional: ['from', 'until', 'set', 'resumptionToken'] },
  GetRecord: { required: ['identifier', 'metadataPrefix'], optional: [] },
};

const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const now = () => new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');

function xml(body, status = 200) {
  return new Response(body, { status, headers: { 'content-type': 'text/xml; charset=utf-8', 'access-control-allow-origin': '*' } });
}

function error(conf, params, code, message) {
  // per the protocol, the request element carries the arguments only when they are valid
  const attrs = code === 'badVerb' || code === 'badArgument'
    ? '' : Object.entries(params).map(([k, v]) => ` ${k}="${esc(v)}"`).join('');
  return xml(`<?xml version="1.0" encoding="UTF-8"?>
<OAI-PMH xmlns="http://www.openarchives.org/OAI/2.0/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="http://www.openarchives.org/OAI/2.0/ http://www.openarchives.org/OAI/2.0/OAI-PMH.xsd">
  <responseDate>${now()}</responseDate>
  <request${attrs}>${esc(conf.base_url || '')}</request>
  <error code="${code}">${esc(message)}</error>
</OAI-PMH>
`);
}

async function asset(context, path) {
  const res = await context.env.ASSETS.fetch(new URL(`${DIR}/${path}`, context.request.url));
  return res.ok ? res : null;
}

async function file(context, path) {
  const res = await asset(context, path);
  return res ? xml(await res.text()) : null;
}

// "2026-11-27" as from means 00:00:00 of that day, as until the end of that day
const bound = (value, end) => (value.length === 10 ? `${value}T${end ? '23:59:59' : '00:00:00'}Z` : value);

export async function onRequest(context) {
  const { request } = context;
  const confRes = await asset(context, 'endpoint.json');
  if (!confRes) return new Response('OAI-PMH is not built for this deployment', { status: 503 });
  const conf = await confRes.json();
  const idPrefix = conf.identifier_prefix || '';
  const localOf = (identifier) => (identifier.startsWith(idPrefix) ? identifier.slice(idPrefix.length) : '');

  let search = new URL(request.url).searchParams;
  if (request.method === 'POST') search = new URLSearchParams(await request.text());
  else if (request.method !== 'GET' && request.method !== 'HEAD') return new Response('Method Not Allowed', { status: 405 });

  const params = {};
  for (const [k, v] of search) {
    if (k in params) return error(conf, {}, 'badArgument', `Repeated argument: ${k}`);
    params[k] = v;
  }
  const verb = params.verb;
  const spec = ARGS[verb];
  if (!spec) return error(conf, {}, 'badVerb', verb ? `Illegal verb: ${verb}` : 'Missing verb');
  const allowed = new Set(['verb', ...spec.required, ...spec.optional]);
  for (const k of Object.keys(params)) {
    if (!allowed.has(k)) return error(conf, {}, 'badArgument', `Illegal argument: ${k}`);
  }
  if (params.resumptionToken !== undefined) {
    if (Object.keys(params).length > 2) return error(conf, {}, 'badArgument', 'resumptionToken is exclusive');
    return error(conf, params, 'badResumptionToken', 'This repository does not issue resumption tokens');
  }
  for (const k of spec.required) {
    if (!params[k]) return error(conf, {}, 'badArgument', `Missing argument: ${k}`);
  }
  for (const k of ['from', 'until']) {
    if (params[k] !== undefined && !DATE.test(params[k])) return error(conf, {}, 'badArgument', `Bad date: ${k}`);
  }
  if (params.from && params.until && params.from.length !== params.until.length) {
    return error(conf, {}, 'badArgument', 'from and until must have the same granularity');
  }
  if (params.from && params.until && params.from > params.until) {
    return error(conf, {}, 'badArgument', 'from is later than until');
  }

  if (verb === 'Identify' || verb === 'ListMetadataFormats' || verb === 'ListSets') {
    if (verb === 'ListMetadataFormats' && params.identifier) {
      const local = localOf(params.identifier);
      const first = (conf.formats || [])[0];
      if (!SAFE.test(local) || !first || !(await asset(context, `GetRecord/${first}/${local}.xml`))) {
        return error(conf, params, 'idDoesNotExist', 'No such identifier');
      }
    }
    return (await file(context, `${verb}.xml`)) || error(conf, params, 'badArgument', 'Not available');
  }

  const prefix = params.metadataPrefix;
  if (!(conf.formats || []).includes(prefix)) {
    return error(conf, params, 'cannotDisseminateFormat', `Unknown metadataPrefix: ${prefix}`);
  }

  if (verb === 'GetRecord') {
    const local = localOf(params.identifier);
    const res = SAFE.test(local) && (await file(context, `GetRecord/${prefix}/${local}.xml`));
    return res || error(conf, params, 'idDoesNotExist', 'No such identifier');
  }

  // ListRecords / ListIdentifiers
  if (conf.datestamp) {
    if ((params.from && bound(params.from, false) > conf.datestamp)
      || (params.until && bound(params.until, true) < conf.datestamp)) {
      return error(conf, params, 'noRecordsMatch', 'No records match');
    }
  }
  if (params.set !== undefined) {
    if (!SAFE.test(params.set)) return error(conf, params, 'noRecordsMatch', 'No records match');
    return (await file(context, `${verb}/${prefix}/${params.set}.xml`)) || error(conf, params, 'noRecordsMatch', 'No records match');
  }
  return (await file(context, `${verb}/${prefix}.xml`)) || error(conf, params, 'noRecordsMatch', 'No records match');
}
