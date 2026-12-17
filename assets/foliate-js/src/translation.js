// Read-only lookup for selection translation. Both reader bundles expose
// reader.view.book. Don't change the reader's search, highlights or location.
window.findTranslationExamples = async (term, selection) => {
  const view = window.reader?.view
  const sections = view?.book?.sections
  if (!sections?.length || !term || Array.from(term).length > 40 ||
      !selection.includes(term)) return []
  const here = view.lastLocation?.section?.current ?? 0
  const results = new Set()
  const deadline = Date.now() + 4500
  let visited = 0
  // Read one section at a time, including nearby chapters first.
  for (let distance = 0; distance < sections.length; ++distance) {
    const indices = distance ? [here - distance, here + distance] : [here]
    for (const index of indices) {
      const section = sections[index]
      if (!section?.createDocument || section.linear === 'no') continue
      if (++visited > 32 || Date.now() > deadline || window.reader?.view !== view)
        return [...results]
      try {
        const doc = await section.createDocument()
        if (!doc?.body) continue
        // Only use text, never document metadata, scripts or embedded styles.
        const nodes = doc.body.querySelectorAll('p,li,blockquote,h1,h2,h3,pre,td')
        for (const node of nodes.length ? nodes : doc.body.children) {
          if (Date.now() > deadline) return [...results]
          if (/^(script|style|noscript|template)$/i.test(node.localName)) continue
          const text = (node.textContent || '').replace(/\s+/g, ' ').trim()
          const at = text.indexOf(term)
          if (at < 0 || selection.includes(text)) continue
          const example = text.slice(Math.max(0, at - 55), at + term.length + 55).trim()
          if (example !== term && !selection.includes(example)) results.add(example)
          if (results.size === 3) return [...results]
        }
      } catch {
        // Some formats and individual sections have no extractable text.
      }
    }
  }
  return [...results]
}
