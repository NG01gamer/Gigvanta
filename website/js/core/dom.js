// Building DOM safely. Text is only ever inserted as text: there is no way to
// pass markup through here. Never use innerHTML, outerHTML, insertAdjacentHTML,
// document.write, inline handlers or setAttribute('style', ...) anywhere in the
// site; set dynamic colours through element.style.<prop>.
//
// Nothing here touches `document` at import time, so node --test can import it
// and hand in a fake document with setDocument().

let doc = null;
const theDocument = () => doc || globalThis.document;

/** Tests only: use this object instead of the browser's document. */
export function setDocument(d) { doc = d; }

const SVG_NS = 'http://www.w3.org/2000/svg';
const URL_ATTRS = new Set(['href', 'src', 'action', 'formaction', 'xlink:href']);
const SCRIPT_URL = /^[\u0000- ]*j[\s]*a[\s]*v[\s]*a[\s]*s[\s]*c[\s]*r[\s]*i[\s]*p[\s]*t[\s]*:/i;

function checkAttr(name, value) {
  const n = String(name).toLowerCase();
  if (n.startsWith('on')) throw new Error(`el: event handler attribute "${name}" is not allowed; use props.on`);
  if (n === 'style') throw new Error('el: the style attribute is not allowed; set element.style.<prop>');
  if (n === 'srcdoc') throw new Error('el: srcdoc is not allowed');
  if (URL_ATTRS.has(n) && SCRIPT_URL.test(String(value))) throw new Error(`el: script URL in "${name}"`);
}

function appendChildren(node, children) {
  const d = theDocument();
  for (const c of children) {
    if (c === null || c === undefined || c === false || c === true) continue;
    if (Array.isArray(c)) appendChildren(node, c);
    else if (typeof c === 'string' || typeof c === 'number') node.appendChild(d.createTextNode(String(c)));
    else node.appendChild(c);
  }
}

function apply(node, props) {
  if (props.class) {
    if (node.namespaceURI === SVG_NS) node.setAttribute('class', props.class);
    else node.className = props.class;
  }
  if (props.attrs) {
    for (const [k, v] of Object.entries(props.attrs)) {
      if (v === null || v === undefined || v === false) continue;
      checkAttr(k, v);
      node.setAttribute(k, v === true ? '' : String(v));
    }
  }
  if (props.on) for (const [type, fn] of Object.entries(props.on)) node.addEventListener(type, fn);
  if (props.hidden) node.hidden = true;
  if (props.text !== undefined && props.text !== null) node.textContent = String(props.text);
}

/**
 * el(tag, {class, text, attrs, on, hidden}, ...children) -> HTMLElement.
 * Strings and numbers become text nodes; null, undefined and booleans are skipped;
 * arrays are flattened.
 */
export function el(tag, props = {}, ...children) {
  const node = theDocument().createElement(tag);
  apply(node, props || {});
  appendChildren(node, children);
  return node;
}

/** The same for SVG elements (icons). */
export function svgEl(tag, props = {}, ...children) {
  const node = theDocument().createElementNS(SVG_NS, tag);
  apply(node, props || {});
  appendChildren(node, children);
  return node;
}

/** A decorative 24×24 stroke icon from one path. */
export function icon(d, cls = 'icon') {
  return svgEl('svg', { class: cls, attrs: { viewBox: '0 0 24 24', 'aria-hidden': 'true', focusable: 'false' } },
    svgEl('path', { attrs: { d, fill: 'none', stroke: 'currentColor', 'stroke-width': '2',
                             'stroke-linecap': 'round', 'stroke-linejoin': 'round' } }));
}

export function clear(node) {
  while (node.firstChild) node.removeChild(node.firstChild);
  return node;
}

export function mount(root, node) {
  clear(root);
  appendChildren(root, [node]);
  return root;
}
