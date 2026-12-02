function sanitizePaper(data) {
  const allowed = new Set(("a abbr b blockquote br caption cite code col colgroup dd del details div dl dt em figcaption figure h1 h2 h3 h4 h5 h6 hr i img ins kbd li mark ol p pre q s samp small span strong sub summary sup table tbody td tfoot th thead tr u ul var wbr math maction maligngroup malignmark annotation menclose merror mfenced mfrac mglyph mi mlabeledtr mmultiscripts mn mo mover mpadded mphantom mprescripts mroot mrow ms mspace msqrt mstyle msub msubsup msup mtable mtd mtext mtr munder munderover none semantics svg circle clipPath defs ellipse g line linearGradient mask path pattern polygon polyline radialGradient rect stop text tspan use").toLowerCase().split(" "));
  const drop = new Set("script style iframe frame object embed input form button textarea select svgscript foreignobject template link meta base".split(" "));
  const ordinary = new Set("id class title alt alttext role aria-label aria-hidden display tabindex open colspan rowspan start value align width height scope encoding".split(" "));
  const math = new Set("accent accentunder columnalign columnlines columnspacing depth displaystyle fence form frame lspace mathbackground mathcolor mathsize mathvariant maxsize minsize movablelimits notation rowalign rowlines rowspacing rspace scriptlevel separator stretchy symmetric voffset".split(" "));
  const svg = new Set("viewbox d fill fill-rule fill-opacity stroke stroke-width stroke-linecap stroke-linejoin stroke-dasharray stroke-opacity color opacity transform preserveaspectratio vector-effect cx cy r rx ry x y x1 y1 x2 y2 dx dy points offset stop-color stop-opacity gradientunits gradienttransform text-anchor font-size font-family clip-path mask xmlns".split(" "));
  const inert = document.createElement("template");

  const image = value => /^data:image\/(?:png|jpeg|gif|webp|avif|svg\+xml)(?:[;,])/i.test(value);
  const safeLink = value =>
    /^(?:#[a-z0-9_.~%=-]+|https?:\/\/[^\s]+|mailto:[^\s]+|textfold:\/\/open(?:\/)?\?[^\s]+|\/p\/[a-z0-9_.-]+(?:[?#][^\s]*)?)$/i.test(value) ? value : "";

  function html(value) {
    if (typeof value !== "string") return "";
    inert.innerHTML = value;
    for (const element of [...inert.content.querySelectorAll("*")]) {
      const name = element.localName.toLowerCase();
      if (drop.has(name)) { element.remove(); continue; }
      if (!allowed.has(name)) { element.replaceWith(...element.childNodes); continue; }
      for (const attribute of [...element.attributes]) {
        const key = attribute.name.toLowerCase(), val = attribute.value.trim();
        if (key === "href" && name === "a" && safeLink(val)) {
          element.setAttribute("href", val);
        } else if ((key === "href" || key === "xlink:href") && name === "use" && /^#[a-z0-9_.-]+$/i.test(val)) {
          continue;
        } else if (key === "src" && name === "img" && image(val)) {
          continue;
        } else if (key === "class") {
          element.setAttribute("class", val.split(/\s+/).filter(x => /^(?:ltx_|pf-|language-)/.test(x) && x !== "pf-embed").join(" "));
        } else if (ordinary.has(key) || (element.namespaceURI.endsWith("/MathML") && math.has(key)) ||
                   (element.namespaceURI.endsWith("/svg") && svg.has(key) && !/url\((?!#)/i.test(val))) {
          continue;
        } else {
          element.removeAttributeNode(attribute);
        }
      }
    }
    return inert.innerHTML;
  }

  for (const atom of Object.values(data.atoms)) atom.html = html(atom.html);
  for (const chunk of data.chunks) chunk.html = html(chunk.html);
  for (const block of data.blocks) {
    if (block.html) block.html = html(block.html);
    if (block.title) block.title = html(block.title);
  }
  data.bib = html(data.bib);
  for (const key of ["abs_url", "html_url", "license"]) {
    if (data.meta[key]) data.meta[key] = safeLink(data.meta[key]);
  }
  return data;
}
